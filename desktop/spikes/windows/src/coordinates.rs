/// Aim at the centre of a physical pixel in the virtual desktop.
pub fn absolute(pixel: i32, origin: i32, span: i32) -> Option<i32> {
    let offset = i64::from(pixel) - i64::from(origin);
    (0..i64::from(span))
        .contains(&offset)
        .then(|| (((2 * offset + 1) * 32768) / i64::from(span)) as i32)
}

#[test]
fn negative_origin_and_edges() {
    for x in -1920..3840 {
        let a = absolute(x, -1920, 5760).unwrap();
        assert_eq!(((a * 5760) >> 16) - 1920, x);
    }
    assert_eq!(absolute(3840, -1920, 5760), None);
    assert_eq!(absolute(-1921, -1920, 5760), None);
    assert_eq!(absolute(0, 0, 0), None);
}
