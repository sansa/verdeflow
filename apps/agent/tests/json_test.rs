use verdeflow_agent::json::Json;

#[test]
fn parses_the_full_json_grammar() {
    let doc = Json::parse(
        r#" {"a": [1, -2.5e3, true, false, null], "s": "q\"\\\/\n\u00e9\ud83d\ude00", "o": {}} "#,
    )
    .unwrap();
    let a = doc.get("a").unwrap().as_array().unwrap();
    assert_eq!(a[0].as_f64(), Some(1.0));
    assert_eq!(a[1].as_f64(), Some(-2500.0));
    assert_eq!(a[2], Json::Bool(true));
    assert!(a[4].is_null());
    assert_eq!(doc.get("s").unwrap().as_str(), Some("q\"\\/\né😀"));
    assert_eq!(doc.get("o"), Some(&Json::Obj(vec![])));
    assert_eq!(
        Json::parse("\"plain ünïcode\"").unwrap().as_str(),
        Some("plain ünïcode")
    );
}

#[test]
fn rejects_malformed_json() {
    for bad in [
        "",
        "{",
        "[1,]",
        "{\"a\" 1}",
        "tru",
        "\"open",
        "{} x",
        "\"\\x\"",
    ] {
        assert!(Json::parse(bad).is_err(), "{bad:?} should be rejected");
    }
    let deep = "[".repeat(100) + &"]".repeat(100);
    assert!(Json::parse(&deep).is_err(), "nesting is limited");
}
