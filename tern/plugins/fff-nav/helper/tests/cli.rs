use std::io::Write;
use std::path::PathBuf;
use std::process::{Command, Stdio};

fn run_with_stdin(input: &str) -> std::process::Output {
    let mut child = Command::new(env!("CARGO_BIN_EXE_fff-nav-match"))
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .expect("spawn fff-nav-match");
    child
        .stdin
        .take()
        .expect("stdin")
        .write_all(input.as_bytes())
        .expect("write stdin");
    child.wait_with_output().expect("wait for fff-nav-match")
}

#[test]
fn malformed_json_exits_2_with_empty_stdout() {
    let output = run_with_stdin("{");
    assert_eq!(output.status.code(), Some(2));
    assert!(output.stdout.is_empty(), "stdout: {:?}", output.stdout);
    assert!(!output.stderr.is_empty());
}

#[test]
fn missing_field_exits_2() {
    let output = run_with_stdin(r#"{"query":"a","max_typos":0,"items":[]}"#);
    assert_eq!(output.status.code(), Some(2));
    assert!(output.stdout.is_empty());
}

#[test]
fn match_mode_prints_a_hit() {
    let output = run_with_stdin(
        r#"{"query":"tern-fcf","max_typos":2,"limit":10,"items":[{"id":"a","text":"x /users/a/projects/personal/tern-fff"}]}"#,
    );
    assert_eq!(output.status.code(), Some(0));
    let stdout = String::from_utf8(output.stdout).unwrap();
    let value: serde_json::Value = serde_json::from_str(&stdout).unwrap();
    assert_eq!(value["hits"][0]["id"], "a");
}

struct TempTree(PathBuf);

impl Drop for TempTree {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

/// Creates `<tmp>/fff-nav-dirs-<pid>-<name>/a/tern-fff` and `.../a/other/deep/x`.
fn dir_tree(name: &str) -> TempTree {
    let root = std::env::temp_dir().join(format!("fff-nav-dirs-{}-{name}", std::process::id()));
    let _ = std::fs::remove_dir_all(&root);
    std::fs::create_dir_all(root.join("a/tern-fff")).expect("create a/tern-fff");
    std::fs::create_dir_all(root.join("a/other/deep/x")).expect("create a/other/deep/x");
    TempTree(root)
}

fn run_dirs(args: &[&str]) -> std::process::Output {
    Command::new(env!("CARGO_BIN_EXE_fff-nav-match"))
        .arg("dirs")
        .args(args)
        .output()
        .expect("run fff-nav-match dirs")
}

fn hit_paths(output: &std::process::Output) -> Vec<String> {
    assert_eq!(
        output.status.code(),
        Some(0),
        "stderr: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    let value: serde_json::Value = serde_json::from_slice(&output.stdout).expect("stdout is JSON");
    value["hits"]
        .as_array()
        .expect("hits array")
        .iter()
        .map(|hit| hit["path"].as_str().expect("path string").to_owned())
        .collect()
}

#[test]
fn dirs_finds_tern_fff_directory() {
    let tree = dir_tree("finds");
    let root = tree.0.to_string_lossy().into_owned();
    let paths = hit_paths(&run_dirs(&[
        "--root", &root, "--query", "tern-fff", "--limit", "10",
    ]));
    assert!(
        paths.first().is_some_and(|p| p.ends_with("a/tern-fff")),
        "paths: {paths:?}"
    );
}

#[test]
fn dirs_limit_truncates_hits() {
    let tree = dir_tree("limit");
    let root = tree.0.to_string_lossy().into_owned();
    let paths = hit_paths(&run_dirs(&["--root", &root, "--query", "", "--limit", "2"]));
    assert_eq!(paths.len(), 2, "paths: {paths:?}");
}

#[test]
fn dirs_max_depth_drops_deeper_directories() {
    let tree = dir_tree("depth");
    let root = tree.0.to_string_lossy().into_owned();
    let paths = hit_paths(&run_dirs(&[
        "--root",
        &root,
        "--query",
        "",
        "--limit",
        "100",
        "--max-depth",
        "2",
    ]));
    assert!(
        paths.iter().any(|p| p.ends_with("a/tern-fff")),
        "paths: {paths:?}"
    );
    assert!(
        paths.iter().all(|p| !p.contains("deep")),
        "paths: {paths:?}"
    );
}

#[test]
fn dirs_duplicate_roots_yield_one_hit_per_path() {
    let tree = dir_tree("dupe");
    let root = tree.0.to_string_lossy().into_owned();
    let paths = hit_paths(&run_dirs(&[
        "--root", &root, "--root", &root, "--query", "tern-fff", "--limit", "10",
    ]));
    let matches = paths.iter().filter(|p| p.ends_with("a/tern-fff")).count();
    assert_eq!(matches, 1, "paths: {paths:?}");
}

#[test]
fn dirs_nonexistent_root_exits_2() {
    let output = run_dirs(&[
        "--root",
        "/nonexistent/fff-nav-dirs-test",
        "--query",
        "x",
        "--limit",
        "5",
    ]);
    assert_eq!(output.status.code(), Some(2));
    assert!(output.stdout.is_empty(), "stdout: {:?}", output.stdout);
    assert!(!output.stderr.is_empty());
}
