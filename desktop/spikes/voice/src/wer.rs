//! Normalized Word Error Rate (WER) calculation for ASR evaluation.

use serde::Serialize;

/// Detailed word error rate breakdown against a reference transcript.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct WerReport {
    pub wer: f64,
    pub substitutions: usize,
    pub deletions: usize,
    pub insertions: usize,
    pub reference_words: usize,
    pub hypothesis_words: usize,
}

/// Normalize text for ASR comparison: lowercase, unify apostrophes, keep alphanumeric words.
pub fn normalize_words(text: &str) -> Vec<String> {
    let mut words = Vec::new();
    let mut current = String::new();

    for ch in text.chars() {
        let ch = match ch {
            '\u{2018}' | '\u{2019}' => '\'',
            other => other,
        };
        if ch.is_alphanumeric() {
            for lower in ch.to_lowercase() {
                current.push(lower);
            }
        } else if ch == '\'' && !current.is_empty() {
            current.push('\'');
        } else if !current.is_empty() {
            while current.ends_with('\'') {
                current.pop();
            }
            if !current.is_empty() {
                words.push(std::mem::take(&mut current));
            }
        }
    }

    while current.ends_with('\'') {
        current.pop();
    }
    if !current.is_empty() {
        words.push(current);
    }

    words
}

/// Compute normalized Word Error Rate between `reference` and `hypothesis`.
pub fn compute_wer(reference: &str, hypothesis: &str) -> WerReport {
    let ref_words = normalize_words(reference);
    let hyp_words = normalize_words(hypothesis);
    let n = ref_words.len();
    let m = hyp_words.len();

    if n == 0 {
        return WerReport {
            wer: if m == 0 { 0.0 } else { 1.0 },
            substitutions: 0,
            deletions: 0,
            insertions: m,
            reference_words: 0,
            hypothesis_words: m,
        };
    }

    // Standard Levenshtein DP on word sequences with backtrace for S/D/I breakdown.
    let mut dp = vec![vec![0usize; m + 1]; n + 1];
    for (i, row) in dp.iter_mut().enumerate() {
        row[0] = i;
    }
    for (j, cell) in dp[0].iter_mut().enumerate() {
        *cell = j;
    }

    for i in 1..=n {
        for j in 1..=m {
            let cost = usize::from(ref_words[i - 1] != hyp_words[j - 1]);
            dp[i][j] = (dp[i - 1][j - 1] + cost)
                .min(dp[i - 1][j] + 1)
                .min(dp[i][j - 1] + 1);
        }
    }

    let mut i = n;
    let mut j = m;
    let mut substitutions = 0;
    let mut deletions = 0;
    let mut insertions = 0;

    while i > 0 || j > 0 {
        if i > 0 && j > 0 {
            let cost = usize::from(ref_words[i - 1] != hyp_words[j - 1]);
            if dp[i][j] == dp[i - 1][j - 1] + cost {
                if cost == 1 {
                    substitutions += 1;
                }
                i -= 1;
                j -= 1;
                continue;
            }
        }
        if i > 0 && dp[i][j] == dp[i - 1][j] + 1 {
            deletions += 1;
            i -= 1;
        } else {
            insertions += 1;
            j -= 1;
        }
    }

    let edits = substitutions + deletions + insertions;
    WerReport {
        wer: edits as f64 / n as f64,
        substitutions,
        deletions,
        insertions,
        reference_words: n,
        hypothesis_words: m,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn identical_with_different_punctuation_has_zero_wer() {
        let r = compute_wer(
            "Hello, world! It’s a great day.",
            "hello world it's a great day",
        );
        assert_eq!(r.wer, 0.0);
        assert_eq!(r.substitutions, 0);
        assert_eq!(r.deletions, 0);
        assert_eq!(r.insertions, 0);
        assert_eq!(r.reference_words, 6);
    }

    #[test]
    fn counts_substitutions_deletions_and_insertions() {
        let r = compute_wer("the quick brown fox jumps", "the fast brown fox really jumps over");
        // quick->fast (1 sub), really + over (2 ins) => 3 / 5 = 0.6
        assert_eq!(r.substitutions, 1);
        assert_eq!(r.deletions, 0);
        assert_eq!(r.insertions, 2);
        assert!((r.wer - 0.6).abs() < 1e-9);
    }

    #[test]
    fn empty_hypothesis_is_all_deletions() {
        let r = compute_wer("open the calendar", "");
        assert_eq!(r.deletions, 3);
        assert_eq!(r.wer, 1.0);
    }

    #[test]
    fn both_empty_is_zero() {
        let r = compute_wer("   ... ", "");
        assert_eq!(r.wer, 0.0);
        assert_eq!(r.reference_words, 0);
    }
}
