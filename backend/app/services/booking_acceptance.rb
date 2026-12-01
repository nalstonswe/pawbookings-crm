# Reserves capacity for a pending booking; used by BookingLifecycle#accept,
# which holds the booking lock and owns the transition. Locks every required
# slot, in a consistent order (by id), before checking capacity -- that
# ordering is what keeps two concurrent acceptances from deadlocking each
# other instead of one just waiting briefly.
class BookingAcceptance
  def initialize(booking:)
    @booking = booking
  end

  # Returns true once an allocation exists for every required slot, false
  # (having written nothing) when any slot is missing or full.
  def reserve_capacity
    slots = required_slots(@booking)
    return false if slots.empty?

    locked_slots = AvailabilitySlot.where(id: slots.map(&:id)).order(:id).lock.to_a
    return false unless capacity_available?(locked_slots)

    locked_slots.each { |slot| @booking.booking_allocations.create!(availability_slot: slot) }
    true
  end

  private

  # Every AvailabilitySlot fully inside the requested window: one row for
  # daycare/training, one per night for boarding (see docs/adr/0003).
  def required_slots(booking)
    booking.service_offering.availability_slots
           .where(active: true)
           .where("starts_at >= ? AND ends_at <= ?", booking.requested_starts_at, booking.requested_ends_at)
           .order(:id)
  end

  # Capacity is spent per accepted BOOKING per slot (one BookingAllocation
  # row each), not per pet -- matching the schema (BookingAllocation has no
  # pet reference). A boarding request must find capacity on every
  # required night or none are reserved.
  def capacity_available?(locked_slots)
    locked_slots.all? do |slot|
      accepted_count = slot.booking_allocations.joins(:booking).merge(Booking.where(status: "accepted")).count
      accepted_count < slot.capacity
    end
  end
end
