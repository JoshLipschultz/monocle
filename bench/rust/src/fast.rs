//! impl "rust-unsafe": same algorithm as safe.rs, raw pointers / unchecked access in the hot path.
//! Soundness rests on Corpus validation at load time (offsets monotonic, in range, name len <= 255,
//! lower/bonus blobs same length, masks.len() == count) and on q.len() <= MAXQ.
use crate::common::*;

#[inline(always)]
unsafe fn push(top: &mut TopK, key: u64) {
    let h = top.heap.as_mut_ptr();
    if top.len < K {
        let mut i = top.len;
        top.len += 1;
        while i > 0 {
            let p = (i - 1) / 2;
            if *h.add(p) <= key {
                break;
            }
            *h.add(i) = *h.add(p);
            i = p;
        }
        *h.add(i) = key;
    } else if key > *h {
        let mut i = 0;
        loop {
            let mut c = 2 * i + 1;
            if c >= K {
                break;
            }
            if c + 1 < K && *h.add(c + 1) < *h.add(c) {
                c += 1;
            }
            if *h.add(c) >= key {
                break;
            }
            *h.add(i) = *h.add(c);
            i = c;
        }
        *h.add(i) = key;
    }
}

#[inline(never)]
pub fn scan<const MASK: bool, const BEST: bool>(c: &Corpus, q: &[u8], qmask: u64, top: &mut TopK) -> u32 {
    top.clear();
    let m = q.len();
    assert!(m >= 1 && m <= MAXQ);
    assert!(c.offsets.len() == c.count + 1 && c.masks.len() == c.count);
    let mut matches = 0u32;
    let mut row_a = [NEG; ROW];
    let mut row_b = [NEG; ROW];
    let mut pos = [0usize; MAXQ];
    unsafe {
        let offs = c.offsets.as_ptr();
        let masks = c.masks.as_ptr();
        let lower = c.lower.as_ptr();
        let bonus = c.bonus.as_ptr();
        let qp = q.as_ptr();
        let q0 = *qp;
        let mut start = *offs as usize;
        'names: for id in 0..c.count {
            let s = start;
            let end = *offs.add(id + 1) as usize;
            start = end;
            if MASK && (*masks.add(id) & qmask) != qmask {
                continue;
            }
            let n = end - s;
            let l = lower.add(s);
            let b = bonus.add(s);
            let mut i = 0usize;
            let mut gscore = 0i32;
            let mut last = 0usize;
            let mut j = 0usize;
            let mut qc = q0;
            loop {
                loop {
                    if i >= n {
                        continue 'names;
                    }
                    if *l.add(i) == qc {
                        break;
                    }
                    i += 1;
                }
                *pos.as_mut_ptr().add(j) = i;
                if !BEST {
                    gscore += 16 + *b.add(i) as i32;
                    if j > 0 {
                        let gap = (i - last) as i32;
                        gscore += if gap == 1 { 6 } else { -(1 + gap) };
                    }
                    last = i;
                }
                i += 1;
                j += 1;
                if j == m {
                    break;
                }
                qc = *qp.add(j);
            }
            matches += 1;
            let score = if BEST { best(l, b, n, qp, m, pos.as_ptr(), row_a.as_mut_ptr(), row_b.as_mut_ptr()) } else { gscore };
            push(top, pack(score, n, id as u32));
        }
    }
    top.finish();
    matches
}

/// Rows are stored shifted by one: row[i + 1] = M[j][i]; row j is computed from pos[j] onwards.
#[inline(always)]
unsafe fn best(l: *const u8, b: *const u8, n: usize, q: *const u8, m: usize, pos: *const usize, row_a: *mut i32, row_b: *mut i32) -> i32 {
    let p0 = *pos;
    let q0 = *q;
    let mut best = NEG;
    if m == 1 {
        // single row: 16 + max bonus over matching positions (the gate guarantees one exists)
        let mut mb = 0u8;
        let ls = std::slice::from_raw_parts(l.add(p0), n - p0);
        let bs = std::slice::from_raw_parts(b.add(p0), n - p0);
        for (&lc, &bc) in ls.iter().zip(bs) {
            mb = mb.max(if lc == q0 { bc } else { 0 });
        }
        return 16 + mb as i32;
    }
    let (mut prev, mut cur) = (row_a, row_b);
    *prev.add(p0) = NEG;
    let mut i = p0;
    while i < n {
        *prev.add(i + 1) = if *l.add(i) == q0 { 16 + *b.add(i) as i32 } else { NEG };
        i += 1;
    }
    let mut pp = p0;
    for j in 1..m {
        let qc = *q.add(j);
        let pj = *pos.add(j);
        let mut g = NEG;
        let mut k = pp;
        while k + 3 <= pj {
            g = g.max(*prev.add(k + 1) + k as i32);
            k += 1;
        }
        let mut e = g - pj as i32;
        *cur.add(pj) = NEG;
        best = NEG;
        let mut i = pj;
        while i < n {
            e = (e - 1).max(*prev.add(i - 1) - 3);
            let v = if *l.add(i) == qc { 16 + *b.add(i) as i32 + (*prev.add(i) + 6).max(e) } else { NEG };
            *cur.add(i + 1) = v;
            best = best.max(v);
            i += 1;
        }
        pp = pj;
        std::mem::swap(&mut prev, &mut cur);
    }
    best
}
