//! `usage-tui --status` as tmux runs it: the program itself, in a home folder
//! made here. A digest of its own is in the place where the program looks by
//! default, so a mistake shows that one's number and never a real one.

use std::path::{Path, PathBuf};
use std::process::{Command, Output};

/// The golden digest, the first number in its line this one.
fn digest(percent: i64) -> String {
    let golden = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../Tests/UsageCoreTests/Fixtures/digest/live-state-v1.json");
    let mut digest: serde_json::Value =
        serde_json::from_slice(&std::fs::read(golden).unwrap()).unwrap();
    let number = &mut digest["menuBarCells"][0]["segments"][0]["percent"];
    assert!(number.is_i64());
    *number = percent.into();
    digest.to_string()
}

fn run(home: &Path, args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_usage-tui"))
        .env_clear()
        .env("HOME", home)
        // Its colors have digits too.
        .env("NO_COLOR", "1")
        .args(args)
        .output()
        .unwrap()
}

#[test]
fn status_reads_the_digest_it_is_given() {
    let home = std::env::temp_dir().join(format!("usage-tui-home-{}", std::process::id()));
    let place = home.join("Library/Application Support/io.github.avihut.AgentUsage");
    std::fs::create_dir_all(&place).unwrap();
    std::fs::write(place.join("live-state.json"), digest(77)).unwrap();
    let named = home.join("named.json");
    std::fs::write(&named, digest(13)).unwrap();
    let (named, missing) = (named.to_str().unwrap(), home.join("missing.json"));
    let missing = missing.to_str().unwrap();
    let line = |args: &[&str]| {
        let output = run(&home, args);
        assert!(output.status.success(), "{args:?}: {output:?}");
        String::from_utf8(output.stdout).unwrap()
    };

    let own = line(&["--status"]);
    assert!(own.contains(" S77"), "{own}");
    let given = line(&["--digest", named, "--status"]);
    assert_eq!(given, own.replace("S77", "S13"));
    assert_eq!(line(&["--status", "--digest", named]), given);
    // Never the default one instead.
    for args in [
        ["--digest", missing, "--status"],
        ["--status", "--digest", missing],
    ] {
        assert_eq!(line(&args), "usage: engine offline\n");
    }
    // A mistake is one on either side, and prints no line.
    for args in [["--digets", "--status"], ["--status", "--digets"]] {
        let output = run(&home, &args);
        assert_eq!(output.status.code(), Some(2), "{output:?}");
        assert!(output.stdout.is_empty(), "{output:?}");
        let said = String::from_utf8(output.stderr).unwrap();
        assert_eq!(said, "unknown argument '--digets' (try --help)\n");
    }
    std::fs::remove_dir_all(&home).unwrap();
}
