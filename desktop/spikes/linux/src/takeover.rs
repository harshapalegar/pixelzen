//! XI2 identifies the source device, not the client that sent an XTest event.
#[derive(PartialEq, Debug)]
pub enum Decision {
    Stop,
    ExpectedSynthetic,
}
pub fn classify(source: u16, xtest: Option<u16>, matches_pending: bool) -> Decision {
    if matches_pending && xtest == Some(source) {
        Decision::ExpectedSynthetic
    } else {
        Decision::Stop
    }
}

#[cfg(test)]
mod tests {
    use super::{Decision::*, *};
    #[test]
    fn any_unexplained_input_stops() {
        assert_eq!(classify(2, None, true), Stop);
        assert_eq!(classify(3, Some(2), true), Stop);
        assert_eq!(classify(2, Some(2), false), Stop);
        assert_eq!(classify(2, Some(2), true), ExpectedSynthetic);
    }
}
