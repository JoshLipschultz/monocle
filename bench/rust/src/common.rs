//! Shared, non-hot-path pieces: corpus layout, top-K container, constants.
#![forbid(unsafe_code)]

pub const K: usize = 50;
pub const MAXQ: usize = 16;
pub const NEG: i32 = -(1 << 28);
pub const ROW: usize = 258;
const BIAS: i32 = 1 << 20;

pub struct Corpus {
    pub count: usize,
    pub offsets: Vec<u32>, // count+1, validated monotonic, each name <= 255 bytes
    pub lower: Vec<u8>,    // lowered blob
    pub bonus: Vec<u8>,    // bonus(i) per blob byte
    pub masks: Vec<u64>,   // prefilter mask per name
}

/// Bounded min-heap of packed keys. Larger key == better match.
/// key = (score + BIAS) << 40 | (255 - len) << 32 | !id
pub struct TopK {
    pub heap: [u64; K],
    pub len: usize,
}

#[inline(always)]
pub fn pack(score: i32, len: usize, id: u32) -> u64 {
    (((score + BIAS) as u64) << 40) | (((255 - len) as u64) << 32) | (!id) as u64
}
pub fn unpack(key: u64) -> (u32, i32) {
    (!(key as u32), (key >> 40) as i32 - BIAS)
}

impl TopK {
    pub fn new() -> Self {
        TopK { heap: [0; K], len: 0 }
    }
    #[inline(always)]
    pub fn clear(&mut self) {
        self.len = 0;
    }
    /// Safe push (bounds-checked indexing).
    #[inline(always)]
    pub fn push(&mut self, key: u64) {
        if self.len < K {
            let mut i = self.len;
            self.len += 1;
            while i > 0 {
                let p = (i - 1) / 2;
                if self.heap[p] <= key {
                    break;
                }
                self.heap[i] = self.heap[p];
                i = p;
            }
            self.heap[i] = key;
        } else if key > self.heap[0] {
            let mut i = 0;
            loop {
                let mut c = 2 * i + 1;
                if c >= K {
                    break;
                }
                if c + 1 < K && self.heap[c + 1] < self.heap[c] {
                    c += 1;
                }
                if self.heap[c] >= key {
                    break;
                }
                self.heap[i] = self.heap[c];
                i = c;
            }
            self.heap[i] = key;
        }
    }
    /// Final ordering of the <= K survivors, best first. Called inside the timed region.
    #[inline(always)]
    pub fn finish(&mut self) {
        self.heap[..self.len].sort_unstable_by(|a, b| b.cmp(a));
    }
}
