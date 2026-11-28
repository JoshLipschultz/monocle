//! impl "rust-safe": slices, iterators, ordinary bounds checks. No unsafe.
#![forbid(unsafe_code)]
use crate::common::*;

/// Scan + score + top-K for one query. Returns match count; `top` holds the ordered top-K.
#[inline(never)]
pub fn scan<const MASK: bool, const BEST: bool>(c: &Corpus, q: &[u8], qmask: u64, top: &mut TopK) -> u32 {
    top.clear();
    let m = q.len();
    assert!(m >= 1 && m <= MAXQ);
    let mut matches = 0u32;
    let mut row_a = [NEG; ROW];
    let mut row_b = [NEG; ROW];
    let mut pos = [0usize; MAXQ];
    let mut start = c.offsets[0] as usize;
    'names: for (id, (&end, &mask)) in c.offsets[1..].iter().zip(c.masks.iter()).enumerate() {
        let s = start;
        let end = end as usize;
        start = end;
        if MASK && (mask & qmask) != qmask {
            continue;
        }
        let l = &c.lower[s..end];
        let b = &c.bonus[s..end];
        // Subsequence gate (leftmost positions); also yields the greedy score.
        let mut i = 0usize;
        let mut gscore = 0i32;
        let mut last = 0usize;
        for (j, &qc) in q.iter().enumerate() {
            match l[i..].iter().position(|&x| x == qc) {
                Some(k) => {
                    let p = i + k;
                    pos[j] = p;
                    if !BEST {
                        gscore += 16 + b[p] as i32;
                        if j > 0 {
                            let gap = (p - last) as i32;
                            gscore += if gap == 1 { 6 } else { -(1 + gap) };
                        }
                        last = p;
                    }
                    i = p + 1;
                }
                None => continue 'names,
            }
        }
        matches += 1;
        let score = if BEST { best(l, b, q, &pos, &mut row_a, &mut row_b) } else { gscore };
        top.push(pack(score, l.len(), id as u32));
    }
    top.finish();
    matches
}

/// Affine-gap DP of BENCH.md. Rows are stored shifted by one: row[i + 1] = M[j][i].
/// Row j is only computed from pos[j] (leftmost possible match of q[j]) onwards.
#[inline(always)]
fn best(l: &[u8], b: &[u8], q: &[u8], pos: &[usize; MAXQ], row_a: &mut [i32; ROW], row_b: &mut [i32; ROW]) -> i32 {
    let m = q.len();
    let p0 = pos[0];
    let q0 = q[0];
    let mut best = NEG;
    if m == 1 {
        // single row: 16 + max bonus over matching positions (the gate guarantees one exists)
        let mut mb = 0u8;
        for (&lc, &bc) in l[p0..].iter().zip(&b[p0..]) {
            mb = mb.max(if lc == q0 { bc } else { 0 });
        }
        return 16 + mb as i32;
    }
    let (mut prev, mut cur) = (row_a, row_b);
    prev[p0] = NEG; // M[0][p0 - 1]
    for ((&lc, &bc), out) in l[p0..].iter().zip(&b[p0..]).zip(prev[p0 + 1..].iter_mut()) {
        *out = if lc == q0 { 16 + bc as i32 } else { NEG };
    }
    for j in 1..m {
        let qc = q[j];
        let pj = pos[j];
        let pp = pos[j - 1];
        // E[j-1][pj-1] = max_{k in pp..=pj-3} (M[j-1][k] + k) - pj   (closed form of the gap recurrence)
        let mut g = NEG;
        if pj >= pp + 3 {
            for (k, &v) in (pp..).zip(prev[pp + 1..pj - 1].iter()) {
                g = g.max(v + k as i32);
            }
        }
        let mut e = g - pj as i32;
        cur[pj] = NEG; // M[j][pj - 1]
        best = NEG;
        let lw = &l[pj..];
        let bw = &b[pj..];
        let m2 = &prev[pj - 1..]; // M[j-1][i-2]
        let m1 = &prev[pj..]; // M[j-1][i-1]
        let cw = &mut cur[pj + 1..];
        for ((((&lc, &bc), &v2), &v1), out) in lw.iter().zip(bw).zip(m2).zip(m1).zip(cw.iter_mut()) {
            e = (e - 1).max(v2 - 3);
            let v = if lc == qc { 16 + bc as i32 + (v1 + 6).max(e) } else { NEG };
            *out = v;
            best = best.max(v);
        }
        std::mem::swap(&mut prev, &mut cur);
    }
    best
}
