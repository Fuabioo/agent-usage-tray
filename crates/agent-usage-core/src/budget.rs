//! How a weekly limit is spread over the days someone works.

pub const DEFAULT_WORK_DAYS: u8 = 5;

/// Work days per weekly cycle, always 1 to 7.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct WorkDays(u8);

impl WorkDays {
    /// `None` outside 1 to 7.
    pub fn new(days: u64) -> Option<Self> {
        (1..=7).contains(&days).then_some(WorkDays(days as u8))
    }

    pub fn get(self) -> u8 {
        self.0
    }

    /// Percent of the week one work day may use: the whole week split evenly.
    pub fn daily_budget(self) -> f64 {
        100.0 / f64::from(self.0)
    }
}

impl Default for WorkDays {
    fn default() -> Self {
        WorkDays(DEFAULT_WORK_DAYS)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_one_to_seven_days_are_accepted() {
        assert!(WorkDays::new(0).is_none());
        assert!(WorkDays::new(8).is_none());
        assert!(WorkDays::new(257).is_none());
        assert_eq!(WorkDays::new(7).unwrap().get(), 7);
    }

    #[test]
    fn every_split_spends_exactly_one_week() {
        for days in 1..=7 {
            let split = WorkDays::new(days).unwrap();
            assert!((split.daily_budget() * days as f64 - 100.0).abs() < 1e-9);
        }
        assert_eq!(WorkDays::default().daily_budget(), 20.0);
    }
}
