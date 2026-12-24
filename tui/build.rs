//! The version is the repository's, read from its one source: the crate's own
//! `version` sat at 0.76.1 for 26 releases because nothing moved it (#11).

fn main() {
    let identity = "../Sources/UsageCore/AppIdentity.swift";
    println!("cargo:rerun-if-changed={identity}");
    let source = std::fs::read_to_string(identity)
        .unwrap_or_else(|error| panic!("{identity}: {error} (build from the repository)"));
    let version = source
        .split_once("static let version = \"")
        .and_then(|(_, rest)| rest.split_once('"'))
        .map(|(version, _)| version)
        .unwrap_or_else(|| panic!("{identity} names no version"));
    println!("cargo:rustc-env=AGENT_USAGE_VERSION={version}");
}
