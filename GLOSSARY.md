# PawBookings CRM

A multi-tenant CRM where pet-service businesses take and manage booking requests from customers.

## Language

**Booking lifecycle**:
The set of legal moves of a **Booking** between its **statuses**, and the effects each move has.
_Avoid_: Booking state, booking workflow

**Status**:
The current position of a **Booking** in its **Booking lifecycle**: pending, accepted, denied, cancelled or completed.
_Avoid_: State

**Booking decision**:
A business's accept or deny of a pending **Booking**. Cancelling is a **Booking lifecycle** move but not a decision.
_Avoid_: Approval, ruling
