require "rails_helper"

RSpec::Matchers.define_negated_matcher :not_change, :change
RSpec::Matchers.define_negated_matcher :not_have_enqueued_job, :have_enqueued_job

RSpec.describe BookingLifecycle, type: :model do
  let(:business) { create(:business) }
  let(:offering) { create(:service_offering, business: business) }
  let(:customer) { create(:user) }
  let(:actor) { create(:user) }
  let!(:pet) { create(:pet, business: business, user: customer) }

  before { create(:membership, business: business, user: customer) }

  def make_booking(starts_at:, ends_at:)
    booking = business.bookings.create!(
      customer: customer, service_offering: offering,
      requested_starts_at: starts_at, requested_ends_at: ends_at
    )
    booking.booking_pets.create!(pet: pet)
    booking
  end

  it "accepts a pending booking and creates an allocation when capacity exists" do
    slot = create(:availability_slot, service_offering: offering, business: business,
                                       starts_at: 1.day.from_now, ends_at: 2.days.from_now, capacity: 1)
    booking = make_booking(starts_at: slot.starts_at, ends_at: slot.ends_at)

    result = described_class.new(booking: booking, actor: actor).accept

    expect(result).to be_success
    expect(result.booking.reload).to be_accepted
    expect(result.booking.booking_allocations.pluck(:availability_slot_id)).to eq([ slot.id ])
  end

  it "reserves every required night for a multi-night boarding booking, or none" do
    boarding = create(:service_offering, :boarding, business: business)
    night1 = create(:availability_slot, service_offering: boarding, business: business,
                                         starts_at: 1.day.from_now, ends_at: 2.days.from_now, capacity: 3)
    night2 = create(:availability_slot, service_offering: boarding, business: business,
                                         starts_at: 2.days.from_now, ends_at: 3.days.from_now, capacity: 1)
    other_customer_booking = business.bookings.create!(
      customer: create(:user), service_offering: boarding, status: "accepted",
      requested_starts_at: night2.starts_at, requested_ends_at: night2.ends_at
    )
    create(:booking_allocation, booking: other_customer_booking, availability_slot: night2)

    booking = business.bookings.create!(
      customer: customer, service_offering: boarding,
      requested_starts_at: night1.starts_at, requested_ends_at: night2.ends_at
    )
    booking.booking_pets.create!(pet: pet)

    result = described_class.new(booking: booking, actor: actor).accept

    expect(result).not_to be_success
    expect(result.error_code).to eq("availability_conflict")
    expect(BookingAllocation.where(booking: booking)).to be_none
  end

  it "returns a conflict when capacity is already exhausted" do
    slot = create(:availability_slot, service_offering: offering, business: business,
                                       starts_at: 1.day.from_now, ends_at: 2.days.from_now, capacity: 1)
    already_accepted = make_booking(starts_at: slot.starts_at, ends_at: slot.ends_at)
    already_accepted.update!(status: :accepted)
    create(:booking_allocation, booking: already_accepted, availability_slot: slot)

    booking = make_booking(starts_at: slot.starts_at, ends_at: slot.ends_at)
    result = described_class.new(booking: booking, actor: actor).accept

    expect(result).not_to be_success
    expect(result.error_code).to eq("availability_conflict")
  end

  it "rejects accepting an already-decided booking predictably" do
    slot = create(:availability_slot, service_offering: offering, business: business,
                                       starts_at: 1.day.from_now, ends_at: 2.days.from_now, capacity: 1)
    booking = make_booking(starts_at: slot.starts_at, ends_at: slot.ends_at)
    booking.update!(status: :denied)

    result = described_class.new(booking: booking, actor: actor).accept

    expect(result).not_to be_success
    expect(result.error_code).to eq("invalid_state_transition")
  end

  it "does not overbook the last available place under concurrent acceptance", :concurrency do
    slot = create(:availability_slot, service_offering: offering, business: business,
                                       starts_at: 1.day.from_now, ends_at: 2.days.from_now, capacity: 1)
    booking_a = make_booking(starts_at: slot.starts_at, ends_at: slot.ends_at)
    booking_b = make_booking(starts_at: slot.starts_at, ends_at: slot.ends_at)

    ActiveRecord::Base.connection_pool.disconnect!
    results = []
    mutex = Mutex.new
    started = 0

    [ booking_a, booking_b ].map do |booking|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          mutex.synchronize { started += 1 }
          sleep 0.01 until started == 2

          result = described_class.new(booking: booking, actor: actor).accept
          mutex.synchronize { results << result }
        end
      end
    end.each(&:join)

    successes = results.count(&:success?)
    conflicts = results.count { |r| !r.success? && r.error_code == "availability_conflict" }

    expect(successes).to eq(1)
    expect(conflicts).to eq(1)
    expect(BookingAllocation.where(availability_slot: slot).count).to eq(1)
  end

  it "does not let a concurrent accept and deny both decide the same booking", :concurrency do
    slot = create(:availability_slot, service_offering: offering, business: business,
                                       starts_at: 1.day.from_now, ends_at: 2.days.from_now, capacity: 5)
    booking = make_booking(starts_at: slot.starts_at, ends_at: slot.ends_at)

    ActiveRecord::Base.connection_pool.disconnect!
    results = []
    mutex = Mutex.new
    started = 0

    threads = [
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          mutex.synchronize { started += 1 }
          sleep 0.01 until started == 2

          result = described_class.new(booking: booking, actor: actor).accept
          mutex.synchronize { results << [ :accept, result ] }
        end
      end,
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          mutex.synchronize { started += 1 }
          sleep 0.01 until started == 2

          result = described_class.new(booking: booking, actor: actor).deny(reason: "double-booked elsewhere")
          mutex.synchronize { results << [ :deny, result ] }
        end
      end
    ]
    threads.each(&:join)

    successes = results.select { |(_, result)| result.success? }
    failures = results.reject { |(_, result)| result.success? }

    expect(successes.size).to eq(1)
    expect(failures.size).to eq(1)
    expect(failures.first.last.error_code).to eq("invalid_state_transition")
    expect(booking.reload.status).to eq(successes.first.first == :accept ? "accepted" : "denied")
  end

  describe "audit and notification" do
    include ActiveJob::TestHelper

    let(:slot) do
      create(:availability_slot, service_offering: offering, business: business,
                                 starts_at: 1.day.from_now, ends_at: 2.days.from_now, capacity: 1)
    end

    it "records booking.accepted and enqueues the notification after commit" do
      booking = make_booking(starts_at: slot.starts_at, ends_at: slot.ends_at)

      expect { described_class.new(booking: booking, actor: actor).accept }
        .to change { AuditEvent.where(action: "booking.accepted", target: booking, actor: actor).count }.by(1)
        .and have_enqueued_job(BookingAcceptedNotificationJob).with(business_id: business.id, booking_id: booking.id)
    end

    it "records the denial reason and enqueues the denial notification" do
      booking = make_booking(starts_at: slot.starts_at, ends_at: slot.ends_at)

      result = nil
      expect { result = described_class.new(booking: booking, actor: actor).deny(reason: "Fully booked") }
        .to have_enqueued_job(BookingDeniedNotificationJob).with(business_id: business.id, booking_id: booking.id)

      expect(result).to be_success
      expect(result.booking.reload).to be_denied
      expect(result.booking.denial_reason).to eq("Fully booked")
      event = AuditEvent.find_by!(action: "booking.denied", target: booking)
      expect(event.metadata).to include("reason" => "Fully booked")
    end

    it "writes no audit event and enqueues nothing when the transition is refused" do
      booking = make_booking(starts_at: slot.starts_at, ends_at: slot.ends_at)
      booking.update!(status: :denied)

      expect { described_class.new(booking: booking, actor: actor).accept }
        .to not_change(AuditEvent, :count).and not_have_enqueued_job

      expect { described_class.new(booking: booking, actor: actor).deny }
        .to not_change(AuditEvent, :count).and not_have_enqueued_job
    end

    it "writes no audit event when accept finds no capacity" do
      booking = make_booking(starts_at: slot.starts_at, ends_at: slot.ends_at)
      slot.update!(active: false)

      result = nil
      expect { result = described_class.new(booking: booking, actor: actor).accept }
        .to not_change(AuditEvent, :count).and not_have_enqueued_job

      expect(result.error_code).to eq("availability_conflict")
      expect(booking.reload).to be_pending
    end

    it "rolls back the status change when the audit event cannot be written" do
      booking = make_booking(starts_at: slot.starts_at, ends_at: slot.ends_at)
      allow(AuditEvent).to receive(:record!).and_raise(ActiveRecord::RecordInvalid)

      expect { described_class.new(booking: booking, actor: actor).accept }.to raise_error(ActiveRecord::RecordInvalid)

      expect(booking.reload).to be_pending
      expect(booking.booking_allocations).to be_empty
    end
  end

  describe "#cancel" do
    it "cancels a pending booking and audits the previous status" do
      booking = create(:booking)

      result = described_class.new(booking: booking, actor: actor).cancel

      expect(result).to be_success
      expect(result.booking.reload).to be_cancelled
      event = AuditEvent.find_by!(action: "booking.cancelled", target: booking)
      expect(event.metadata).to include("previous_status" => "pending")
    end

    it "cancels an accepted booking and releases its allocations" do
      booking = create(:booking, :accepted)
      allocation = create(:booking_allocation, booking: booking)

      result = described_class.new(booking: booking, actor: actor).cancel

      expect(result).to be_success
      expect(BookingAllocation.exists?(allocation.id)).to be(false)
      expect(AuditEvent.find_by!(action: "booking.cancelled", target: booking).metadata)
        .to include("previous_status" => "accepted")
    end

    it "refuses to cancel a denied or already-cancelled booking (repeat attempts are safe)" do
      denied = create(:booking, :denied)
      cancelled = create(:booking)
      described_class.new(booking: cancelled, actor: actor).cancel

      [ denied, cancelled ].each do |booking|
        result = described_class.new(booking: booking, actor: actor).cancel
        expect(result).not_to be_success
        expect(result.error_code).to eq("invalid_state_transition")
      end
    end
  end
end
