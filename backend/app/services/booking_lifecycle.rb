# Owns every move of a Booking out of its current status (see GLOSSARY.md):
# locking, the status guard, capacity for accepts, the audit event, and the
# notification job. Callers get one Result and map error codes to their own
# transport (HTTP status, etc.); idempotency stays with the caller.
#
# The audit event is written inside the transaction so it commits or rolls
# back with the status change. Jobs are enqueued only after commit.
class BookingLifecycle
  Result = Struct.new(:success?, :booking, :error_code, :error_message, keyword_init: true)

  def initialize(booking:, actor:)
    @booking_id = booking.id
    @actor = actor
  end

  def accept
    transition(allowed: %w[pending], refusal: "accepted again", action: "booking.accepted",
               job: BookingAcceptedNotificationJob) do |booking|
      next availability_conflict(booking) unless BookingAcceptance.new(booking: booking).reserve_capacity

      booking.update!(status: :accepted)
      {}
    end
  end

  def deny(reason: nil)
    transition(allowed: %w[pending], refusal: "denied", action: "booking.denied",
               job: BookingDeniedNotificationJob) do |booking|
      booking.update!(status: :denied, denial_reason: reason)
      { reason: reason }
    end
  end

  # Cancelling an accepted booking releases its allocations so the freed
  # capacity is immediately bookable again.
  def cancel
    transition(allowed: %w[pending accepted], refusal: "cancelled", action: "booking.cancelled") do |booking|
      previous_status = booking.status
      booking.booking_allocations.destroy_all
      booking.update!(status: :cancelled)
      { previous_status: previous_status }
    end
  end

  private

  # The block performs the change and returns audit metadata, or a failure
  # Result (nothing may have been written before returning one).
  def transition(allowed:, refusal:, action:, job: nil)
    outcome = ActiveRecord::Base.transaction do
      booking = Booking.lock.find(@booking_id)
      next invalid_transition(booking, refusal) unless allowed.include?(booking.status)

      metadata = yield booking
      next metadata if metadata.is_a?(Result)

      AuditEvent.record!(business: booking.business, actor: @actor, action: action,
                         target: booking, metadata: metadata)
      Result.new(success?: true, booking: booking)
    end

    if outcome.success? && job
      job.perform_later(business_id: outcome.booking.business_id, booking_id: outcome.booking.id)
    end
    outcome
  end

  def invalid_transition(booking, refusal)
    Result.new(
      success?: false, booking: booking, error_code: "invalid_state_transition",
      error_message: "This booking has already been #{booking.status} and cannot be #{refusal}."
    )
  end

  def availability_conflict(booking)
    Result.new(
      success?: false, booking: booking, error_code: "availability_conflict",
      error_message: "The requested service is no longer available."
    )
  end
end
