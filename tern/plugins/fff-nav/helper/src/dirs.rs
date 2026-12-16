//! `fff-nav-match dirs`: fuzzy-ranks directories under one or more roots.
//!
//! Usage: `fff-nav-match dirs --root <path>... --query <q> --limit N
//! [--max-depth D] [--follow-symlinks]`. Writes `{"hits":[{"path","score"}]}`
//! to stdout, sorted by descending score then ascending path. Hits from all
//! roots are merged (deduplicated by path, keeping the best score) before
//! `--limit` truncates the list. Exit 2 on bad arguments or a root that is not
//! a directory, with the message on stderr and nothing on stdout.

use std::collections::HashMap;
use std::ffi::OsString;
use std::io::{self, Write};
use std::path::PathBuf;
use std::process::ExitCode;

use fff_search::{
    DirSearchConfig, FFFMode, FilePicker, FilePickerOptions, FuzzySearchOptions, PaginationArgs,
    QueryParser,
};
use serde::Serialize;

struct Args {
    roots: Vec<PathBuf>,
    query: String,
    limit: usize,
    max_depth: Option<usize>,
    follow_symlinks: bool,
}

#[derive(Serialize)]
struct Response {
    hits: Vec<Hit>,
}

#[derive(Serialize)]
struct Hit {
    path: String,
    score: i32,
}

pub fn run(args: impl IntoIterator<Item = OsString>) -> ExitCode {
    let args = match parse_args(args) {
        Ok(args) => args,
        Err(msg) => {
            eprintln!("fff-nav-match dirs: {msg}");
            return ExitCode::from(2);
        }
    };
    let response = match search(&args) {
        Ok(response) => response,
        Err(msg) => {
            eprintln!("fff-nav-match dirs: {msg}");
            return ExitCode::FAILURE;
        }
    };

    let mut stdout = io::stdout().lock();
    let written = serde_json::to_writer(&mut stdout, &response)
        .map_err(io::Error::from)
        .and_then(|()| stdout.write_all(b"\n"));
    match written {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("fff-nav-match dirs: writing stdout: {e}");
            ExitCode::FAILURE
        }
    }
}

fn parse_args(args: impl IntoIterator<Item = OsString>) -> Result<Args, String> {
    let mut roots = Vec::new();
    let mut query = None;
    let mut limit = None;
    let mut max_depth = None;
    let mut follow_symlinks = false;

    let mut it = args.into_iter();
    while let Some(flag) = it.next() {
        match flag.to_str() {
            Some("--root") => roots.push(PathBuf::from(next_value(&mut it, "--root")?)),
            Some("--query") => {
                let raw = next_value(&mut it, "--query")?;
                query = Some(
                    raw.into_string()
                        .map_err(|raw| format!("--query is not UTF-8: {raw:?}"))?,
                );
            }
            Some("--limit") => limit = Some(next_number(&mut it, "--limit")?),
            Some("--max-depth") => max_depth = Some(next_number(&mut it, "--max-depth")?),
            Some("--follow-symlinks") => follow_symlinks = true,
            _ => return Err(format!("unknown argument {flag:?}")),
        }
    }

    if roots.is_empty() {
        return Err("at least one --root is required".into());
    }
    let query = query.ok_or("--query is required")?;
    let limit = limit.ok_or("--limit is required")?;

    let roots = roots
        .into_iter()
        .map(|root| {
            let abs =
                std::path::absolute(&root).map_err(|e| format!("root {}: {e}", root.display()))?;
            if !abs.is_dir() {
                return Err(format!("root is not a directory: {}", root.display()));
            }
            Ok(abs)
        })
        .collect::<Result<Vec<_>, String>>()?;

    Ok(Args {
        roots,
        query,
        limit,
        max_depth,
        follow_symlinks,
    })
}

fn next_value(it: &mut impl Iterator<Item = OsString>, flag: &str) -> Result<OsString, String> {
    it.next().ok_or_else(|| format!("{flag} needs a value"))
}

fn next_number(it: &mut impl Iterator<Item = OsString>, flag: &str) -> Result<usize, String> {
    let raw = next_value(it, flag)?;
    raw.to_str()
        .and_then(|s| s.parse().ok())
        .ok_or_else(|| format!("{flag} needs a non-negative integer, got {raw:?}"))
}

fn search(args: &Args) -> Result<Response, String> {
    let parsed = QueryParser::new(DirSearchConfig).parse(&args.query);
    let mut best: HashMap<String, i32> = HashMap::new();

    for root in &args.roots {
        // `watch` defaults to true, which would start a background watcher per query.
        let mut picker = FilePicker::new(FilePickerOptions {
            base_path: root.to_string_lossy().into_owned(),
            watch: false,
            follow_symlinks: args.follow_symlinks,
            mode: FFFMode::Ai,
            ..Default::default()
        })
        .map_err(|e| format!("indexing {}: {e}", root.display()))?;
        picker
            .collect_files()
            .map_err(|e| format!("indexing {}: {e}", root.display()))?;

        // Request every match so that the depth filter and the merged limit apply
        // to the full result set, not to a per-root prefix.
        let total = picker.get_dirs().len().max(1);
        let result = picker.fuzzy_search_directories(
            &parsed,
            FuzzySearchOptions {
                max_threads: 0,
                current_file: None,
                project_path: None,
                combo_boost_score_multiplier: 0,
                min_combo_count: 0,
                pagination: PaginationArgs {
                    offset: 0,
                    limit: total,
                },
            },
        );

        let base = picker.base_path();
        for (item, score) in result.items.iter().zip(result.scores.iter()) {
            let abs = item.absolute_path(&picker, base);
            if let Some(max) = args.max_depth {
                let depth = abs
                    .strip_prefix(base)
                    .map_or(usize::MAX, |rel| rel.components().count());
                if depth > max {
                    continue;
                }
            }
            let path = trim_trailing_slash(abs.to_string_lossy().into_owned());
            let best_score = best.entry(path).or_insert(i32::MIN);
            *best_score = (*best_score).max(score.total);
        }
    }

    let mut hits: Vec<Hit> = best
        .into_iter()
        .map(|(path, score)| Hit { path, score })
        .collect();
    hits.sort_unstable_by(|a, b| b.score.cmp(&a.score).then_with(|| a.path.cmp(&b.path)));
    hits.truncate(args.limit);
    Ok(Response { hits })
}

/// `fff` reports directories with a trailing `/`. The root `/` keeps its slash.
fn trim_trailing_slash(mut path: String) -> String {
    while path.len() > 1 && path.ends_with('/') {
        path.pop();
    }
    path
}
