//! Phase 0 engine benchmark, Rust arm. See ../BENCH.md.
mod common;
mod fast;
mod safe;

use common::*;
use nucleo_matcher::{Config, Matcher, Utf32Str, Utf32String};
use std::hint::black_box;
use std::time::Instant;

fn class(c: u8) -> u8 {
    match c {
        b'A'..=b'Z' => 0,
        b'a'..=b'z' | 0x80..=0xff => 1,
        b'0'..=b'9' => 2,
        _ => 3,
    }
}
fn mask_of(lowered: &[u8]) -> u64 {
    let mut m = 0u64;
    for &c in lowered {
        m |= match c {
            b'a'..=b'z' => 1u64 << (c - b'a'),
            b'0'..=b'9' => 1u64 << (26 + (c - b'0')),
            _ => 1u64 << 36,
        };
    }
    m
}

fn load(path: &str) -> (Corpus, Vec<u8>) {
    let data = std::fs::read(path).expect("read corpus");
    let u32at = |o: usize| u32::from_le_bytes(data[o..o + 4].try_into().unwrap());
    let count = u32at(0) as usize;
    let base = 4 + 4 * (count + 1);
    let blob = &data[base..];
    let offsets: Vec<u32> = (0..=count).map(|i| u32at(4 + 4 * i)).collect();
    for w in offsets.windows(2) {
        assert!(w[0] <= w[1] && w[1] - w[0] <= 255, "bad offsets");
    }
    assert!(*offsets.last().unwrap() as usize <= blob.len(), "offsets out of range");
    let lower: Vec<u8> = blob.iter().map(|c| c.to_ascii_lowercase()).collect();
    let mut bonus = vec![0u8; blob.len()];
    let mut masks = Vec::with_capacity(count);
    for id in 0..count {
        let (s, e) = (offsets[id] as usize, offsets[id + 1] as usize);
        for i in s..e {
            bonus[i] = if i == s {
                10
            } else {
                let (p, k) = (class(blob[i - 1]), class(blob[i]));
                if p == 3 && k != 3 {
                    8
                } else if p == 1 && k == 0 {
                    7
                } else if p != 2 && k == 2 {
                    6
                } else {
                    0
                }
            };
        }
        masks.push(mask_of(&lower[s..e]));
    }
    let blob = blob.to_vec();
    (Corpus { count, offsets, lower, bonus, masks }, blob)
}

fn fnv(matches: u32, top: &[(u32, i32)]) -> u64 {
    let mut h = 0xcbf29ce484222325u64;
    let mut feed = |bs: [u8; 4]| {
        for b in bs {
            h = (h ^ b as u64).wrapping_mul(0x100000001b3);
        }
    };
    feed(matches.to_le_bytes());
    for &(id, sc) in top {
        feed(id.to_le_bytes());
        feed(sc.to_le_bytes());
    }
    h
}

struct Stat {
    matches: u32,
    checksum: u64,
    min: f64,
    med: f64,
    p99: f64,
}

/// 3 warm-up runs, then `n` timed runs of the whole query (scan + score + top-K incl. final ordering).
fn time_it(n: usize, mut f: impl FnMut(&mut TopK) -> u32) -> Stat {
    let mut top = TopK::new();
    for _ in 0..3 {
        black_box(f(black_box(&mut top)));
    }
    let mut ts = Vec::with_capacity(n);
    let mut matches = 0;
    let mut checksum = 0;
    for r in 0..n {
        let t0 = Instant::now();
        let mc = f(black_box(&mut top));
        black_box(&top.heap);
        let dt = t0.elapsed();
        ts.push(dt.as_nanos() as f64 / 1000.0);
        // checksum (outside the timed region) from every timed run's own output; all must agree
        let dec: Vec<(u32, i32)> = top.heap[..top.len].iter().map(|&k| unpack(k)).collect();
        let cs = fnv(mc, &dec);
        if r > 0 {
            assert!(cs == checksum && mc == matches, "non-deterministic result");
        }
        matches = mc;
        checksum = cs;
    }
    ts.sort_by(|a, b| a.partial_cmp(b).unwrap());
    let med = if n % 2 == 1 { ts[n / 2] } else { (ts[n / 2 - 1] + ts[n / 2]) / 2.0 };
    let p99 = ts[((0.99 * n as f64).ceil() as usize).clamp(1, n) - 1]; // nearest-rank
    Stat { matches, checksum, min: ts[0], med, p99 }
}

fn emit(imp: &str, corpus: &str, variant: &str, q: &str, s: &Stat, with_checksum: bool) {
    let cs = if with_checksum { format!("\"checksum\":\"{:016x}\",", s.checksum) } else { String::new() };
    println!(
        "{{\"impl\":\"{}\",\"corpus\":\"{}\",\"variant\":\"{}\",\"query\":\"{}\",\"matches\":{},{}\"min_us\":{:.3},\"med_us\":{:.3},\"p99_us\":{:.3}}}",
        imp, corpus, variant, q, s.matches, cs, s.min, s.med, s.p99
    );
}

type ScanFn = fn(&Corpus, &[u8], u64, &mut TopK) -> u32;

fn main() {
    let args: Vec<String> = std::env::args().collect();
    if args.len() < 4 {
        eprintln!("usage: {} <corpus.bin> <queries.txt> <corpus-label> [impl-filter]", args[0]);
        std::process::exit(2);
    }
    let filter = args.get(4).map(|s| s.as_str());
    let (corpus, blob) = load(&args[1]);
    let label = &args[3];
    let queries: Vec<String> = std::fs::read_to_string(&args[2]).expect("queries").lines().map(|l| l.trim().to_string()).filter(|l| !l.is_empty()).collect();
    let n = if corpus.count < 100_000 { 200 } else { 30 };

    println!(
        "{{\"header\":true,\"impl\":\"rust\",\"corpus\":\"{}\",\"entries\":{},\"runs\":{},\"warmup\":3,\"toolchain\":\"{}\",\"target\":\"{}\",\"build\":\"cargo build --release\",\"profile\":\"opt-level=3 lto=fat codegen-units=1 panic=abort\",\"rustflags\":\"{}\",\"nucleo\":\"nucleo-matcher 0.3.1, Config::DEFAULT, Matcher::fuzzy_match, haystacks pre-converted to Utf32String outside the timer\",\"percentiles\":\"median = mean of two middle samples, p99 = nearest-rank\",\"clock\":\"std::time::Instant\"}}",
        label, corpus.count, n, env!("BENCH_RUSTC"), env!("BENCH_TARGET"), env!("BENCH_RUSTFLAGS")
    );

    let impls: [(&str, [(&str, ScanFn); 4]); 2] = [
        (
            "rust-safe",
            [
                ("best+mask", safe::scan::<true, true> as ScanFn),
                ("best", safe::scan::<false, true>),
                ("greedy+mask", safe::scan::<true, false>),
                ("greedy", safe::scan::<false, false>),
            ],
        ),
        (
            "rust-unsafe",
            [
                ("best+mask", fast::scan::<true, true> as ScanFn),
                ("best", fast::scan::<false, true>),
                ("greedy+mask", fast::scan::<true, false>),
                ("greedy", fast::scan::<false, false>),
            ],
        ),
    ];
    for (imp, variants) in impls.iter() {
        if filter.map_or(false, |f| f != *imp) {
            continue;
        }
        for (variant, f) in variants.iter() {
            for q in &queries {
                let qb = q.as_bytes();
                let qm = mask_of(qb);
                let st = time_it(n, |top| f(black_box(&corpus), black_box(qb), black_box(qm), top));
                emit(imp, label, variant, q, &st, true);
            }
        }
    }

    if filter.map_or(true, |f| f == "rust-nucleo") {
        // Off-the-shelf comparison: different scoring, no checksum.
        let hay: Vec<Utf32String> = (0..corpus.count)
            .map(|i| {
                let b = &blob[corpus.offsets[i] as usize..corpus.offsets[i + 1] as usize];
                Utf32String::from(&*String::from_utf8_lossy(b))
            })
            .collect();
        let lens: Vec<u8> = (0..corpus.count).map(|i| (corpus.offsets[i + 1] - corpus.offsets[i]) as u8).collect();
        let mut matcher = Matcher::new(Config::DEFAULT);
        for q in &queries {
            let mut buf = Vec::new();
            let needle = Utf32Str::new(q, &mut buf);
            let st = time_it(n, |top| {
                top.clear();
                let mut matches = 0u32;
                for (id, (h, &len)) in black_box(&hay).iter().zip(lens.iter()).enumerate() {
                    if let Some(score) = matcher.fuzzy_match(h.slice(..), black_box(needle)) {
                        matches += 1;
                        top.push(pack(score as i32, len as usize, id as u32));
                    }
                }
                top.finish();
                matches
            });
            emit("rust-nucleo", label, "nucleo", q, &st, false);
        }
    }
}
