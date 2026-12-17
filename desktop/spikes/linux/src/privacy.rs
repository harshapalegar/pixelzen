//! A complete inventory is evidence supplied by the controlled test environment.
//! An empty AT-SPI tree is never such evidence.
#[derive(Debug, PartialEq, Clone, Copy)]
pub enum Window {
    KnownFixture,
    Password,
    Manager,
    Uninspected,
}

pub fn authorize(complete: bool, windows: &[Window]) -> bool {
    complete && !windows.is_empty() && windows.iter().all(|w| *w == Window::KnownFixture)
}

#[cfg(test)]
mod tests {
    use super::{Window::*, *};
    #[test]
    fn unknown_is_never_safe() {
        assert!(!authorize(false, &[KnownFixture]));
        assert!(!authorize(true, &[]));
        for risk in [Manager, Password, Uninspected] {
            assert!(!authorize(true, &[KnownFixture, risk]));
        }
        assert!(authorize(true, &[KnownFixture]));
    }
}
