//! The count of the lines kept above a terminal's screen, the oldest going
//! first once there are `limit`: libghostty-vt keeps them (pruning whole
//! pages, so it may hold more than `limit`; `Screen` shows only the newest
//! `limit`), and this says how many there are and how many came.

const History = @This();

/// The most lines shown above the screen.
limit: usize = 0,
/// The lines above the screen now, at most `limit`.
count: usize = 0,
/// The lines kept since the screen was made, those dropped or cleared
/// since included, so that a view scrolled up can stay on its lines as
/// more come.
total: u64 = 0,

/// Forgets the count; the terminal's own lines go with a reset.
pub fn clear(self: *History) void {
    self.count = 0;
}
