//! `fff-nav-match`: fuzzy-ranks haystacks for the fff-nav Tern plugin.
//!
//! Match mode (no arguments): reads one JSON request from stdin and writes one
//! JSON response to stdout. Exit 0 on success. Exit 2 on bad input, with the
//! message on stderr and nothing on stdout.

mod dirs;

use std::cmp::Reverse;
use std::io::{self, Read, Write};
use std::process::ExitCode;

use neo_frizbee::{Config, Matcher};
use serde::{Deserialize, Serialize};

#[derive(Deserialize)]
struct Request {
    query: String,
    max_typos: u16,
    limit: usize,
    items: Vec<Item>,
}

#[derive(Deserialize)]
struct Item {
    id: String,
    text: String,
}

#[derive(Serialize)]
struct Response<'a> {
    hits: Vec<Hit<'a>>,
}

#[derive(Serialize)]
struct Hit<'a> {
    id: &'a str,
    score: u16,
    exact: bool,
    /// Ascending char (not byte) positions into the item's `text`.
    indices: Vec<u32>,
}

fn main() -> ExitCode {
    match std::env::args_os().nth(1) {
        None => match run_match() {
            Ok(()) => ExitCode::SUCCESS,
            Err(Failure::Input(msg)) => {
                eprintln!("fff-nav-match: {msg}");
                ExitCode::from(2)
            }
            Err(Failure::Output(msg)) => {
                eprintln!("fff-nav-match: {msg}");
                ExitCode::FAILURE
            }
        },
        Some(arg) if arg == "dirs" => dirs::run(std::env::args_os().skip(2)),
        Some(arg) => {
            eprintln!(
                "fff-nav-match: unknown argument {arg:?}; usage: fff-nav-match < request.json, or fff-nav-match dirs --root <path>... --query <q> --limit N"
            );
            ExitCode::from(2)
        }
    }
}

enum Failure {
    /// Malformed request. Exit 2.
    Input(String),
    /// Response could not be written. Exit 1.
    Output(String),
}

fn run_match() -> Result<(), Failure> {
    let mut raw = String::new();
    io::stdin()
        .read_to_string(&mut raw)
        .map_err(|e| Failure::Input(format!("reading stdin: {e}")))?;
    let request: Request = serde_json::from_str(&raw)
        .map_err(|e| Failure::Input(format!("invalid request JSON: {e}")))?;

    let response = Response {
        hits: match_request(&request),
    };

    let mut stdout = io::stdout().lock();
    serde_json::to_writer(&mut stdout, &response)
        .map_err(io::Error::from)
        .and_then(|()| stdout.write_all(b"\n"))
        .map_err(|e| Failure::Output(format!("writing stdout: {e}")))
}

/// Ranks `request.items` against `request.query`. Returns at most
/// `request.limit` hits, ordered by descending score and then ascending input
/// index. An empty query matches nothing.
fn match_request(request: &Request) -> Vec<Hit<'_>> {
    if request.query.is_empty() {
        return Vec::new();
    }

    let config = Config::default().max_typos(Some(request.max_typos));
    let mut matcher = Matcher::new(request.query.as_str(), &config);

    let texts: Vec<&str> = request
        .items
        .iter()
        .map(|item| item.text.as_str())
        .collect();
    let mut matches = matcher.match_list_indices(&texts);
    matches.sort_unstable_by_key(|m| (Reverse(m.score), m.index));
    matches.truncate(request.limit);

    matches
        .into_iter()
        .map(|m| {
            let item = &request.items[m.index as usize];
            Hit {
                id: item.id.as_str(),
                score: m.score,
                exact: m.exact,
                indices: to_char_indices(&item.text, &m.indices),
            }
        })
        .collect()
}

/// Converts the byte offsets reported by neo_frizbee into ascending, distinct
/// char positions. An offset inside a multi-byte char maps to that char.
/// Offsets past the end of `text` are dropped.
fn to_char_indices(text: &str, byte_offsets: &[u32]) -> Vec<u32> {
    let mut wanted = byte_offsets.to_vec();
    wanted.sort_unstable();
    wanted.dedup();
    let mut wanted = wanted.into_iter().peekable();

    // Exclusive byte end of each char: the next char's start, or the text length.
    let char_ends = text
        .char_indices()
        .skip(1)
        .map(|(start, _)| start)
        .chain(std::iter::once(text.len()));

    let mut out = Vec::with_capacity(byte_offsets.len());
    for (char_pos, end) in char_ends.enumerate() {
        while let Some(&byte) = wanted.peek() {
            if byte as usize >= end {
                break;
            }
            out.push(char_pos as u32);
            wanted.next();
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn run(query: &str, max_typos: u16, limit: usize, items: &[(&str, &str)]) -> serde_json::Value {
        let request = Request {
            query: query.to_owned(),
            max_typos,
            limit,
            items: items
                .iter()
                .map(|&(id, text)| Item {
                    id: id.to_owned(),
                    text: text.to_owned(),
                })
                .collect(),
        };
        let response = Response {
            hits: match_request(&request),
        };
        serde_json::to_value(&response).unwrap()
    }

    fn ids(value: &serde_json::Value) -> Vec<&str> {
        value["hits"]
            .as_array()
            .unwrap()
            .iter()
            .map(|h| h["id"].as_str().unwrap())
            .collect()
    }

    /// Records what neo_frizbee returns for `indices`, which `to_char_indices`
    /// must normalize. "é" is 2 bytes: é(0..2) a(2) /(3) b(4) é(5..7).
    #[test]
    fn neo_frizbee_index_order_and_units_probe() {
        let text = "éa/bé";
        let mut matcher = Matcher::new("ab", &Config::default().max_typos(Some(0)));
        let raw = matcher.match_list_indices(&[text]);
        let raw_indices = &raw[0].indices;
        eprintln!("probe raw indices for {text:?} needle \"ab\": {raw_indices:?}");

        assert_eq!(to_char_indices(text, raw_indices), vec![1, 3]);
    }

    #[test]
    fn char_indices_normalize_bytes_to_chars() {
        assert_eq!(to_char_indices("éa/bé", &[4, 2]), vec![1, 3]);
        assert_eq!(to_char_indices("éa/bé", &[2, 2, 3, 4]), vec![1, 2, 3]);
        assert_eq!(to_char_indices("éa", &[1]), vec![0]);
        assert_eq!(to_char_indices("ab", &[0, 9]), vec![0]);
    }

    #[test]
    fn better_match_ranks_first() {
        let value = run(
            "tern",
            0,
            10,
            &[
                ("loose", "x t-e-r-n"),
                ("contiguous", "/home/u/tern"),
                ("none", "unrelated"),
            ],
        );
        assert_eq!(ids(&value), vec!["contiguous", "loose"]);
    }

    #[test]
    fn typo_hit_with_max_typos_two() {
        let value = run(
            "tern-fcf",
            2,
            10,
            &[("a", "/Users/u/projects/personal/tern-fff")],
        );
        assert_eq!(ids(&value), vec!["a"]);
    }

    #[test]
    fn typo_is_a_miss_with_zero_max_typos() {
        let value = run(
            "tern-fcf",
            0,
            10,
            &[("a", "/Users/u/projects/personal/tern-fff")],
        );
        assert_eq!(ids(&value), Vec::<&str>::new());
    }

    #[test]
    fn haystack_with_slashes_reports_ascending_char_indices() {
        let text = "x /users/a/projects/personal/tern-fff";
        let value = run("tern-fff", 0, 10, &[("a", text)]);
        assert_eq!(ids(&value), vec!["a"]);

        let start = (text.len() - "tern-fff".len()) as u32;
        let expected: Vec<u32> = (start..start + 8).collect();
        let indices: Vec<u32> = value["hits"][0]["indices"]
            .as_array()
            .unwrap()
            .iter()
            .map(|v| v.as_u64().unwrap() as u32)
            .collect();
        assert_eq!(indices, expected);
    }

    #[test]
    fn empty_query_returns_no_hits() {
        let value = run("", 2, 10, &[("a", "anything"), ("b", "else")]);
        assert_eq!(value, serde_json::json!({ "hits": [] }));
    }

    #[test]
    fn equal_scores_keep_input_order() {
        let items = [("first", "abc"), ("second", "abc"), ("third", "abc")];
        let value = run("abc", 0, 10, &items);
        assert_eq!(ids(&value), vec!["first", "second", "third"]);
    }

    #[test]
    fn limit_truncates_after_ranking() {
        let value = run(
            "tern",
            0,
            1,
            &[("loose", "x t-e-r-n"), ("contiguous", "/home/u/tern")],
        );
        assert_eq!(ids(&value), vec!["contiguous"]);
    }
}
