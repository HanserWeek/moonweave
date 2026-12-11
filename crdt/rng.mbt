///|
/// Deterministic pseudo random generator used by the simulation, the CLI demo,
/// the benchmarks and the randomised convergence tests.
///
/// It is a xorshift64*: three shifts and an xor per step, no multiplication in
/// the state update, identical results on every backend (wasm-gc, js, native).
/// Determinism matters here — a failing randomised trial has to be reproducible
/// from its seed alone, otherwise a divergence report is not actionable.
pub struct SplitMix {
  mut state : UInt64
}

///|
/// Create a generator. `seed = 0` is remapped, xorshift cannot leave zero.
pub fn SplitMix::new(seed : Int32) -> SplitMix {
  let mut s = seed.to_uint64() | 88172645463325252UL
  if s == 0UL {
    s = 88172645463325252UL
  }
  { state: s, }
}

///|
/// Next raw 64-bit value.
pub fn SplitMix::next(self : SplitMix) -> UInt64 {
  let mut x = self.state
  x = x ^ (x << 13)
  x = x ^ (x >> 7)
  x = x ^ (x << 17)
  self.state = x
  x
}

///|
/// Uniform integer in `[0, bound)`. `bound <= 0` yields `0`.
pub fn SplitMix::below(self : SplitMix, bound : Int32) -> Int32 {
  if bound <= 0 {
    0
  } else {
    (self.next() % bound.to_uint64()).to_int()
  }
}

///|
/// Uniform integer in `[low, high]`.
pub fn SplitMix::between(self : SplitMix, low : Int32, high : Int32) -> Int32 {
  if high <= low {
    low
  } else {
    low + self.below(high - low + 1)
  }
}

///|
/// `true` with probability `percent`%.
pub fn SplitMix::chance(self : SplitMix, percent : Int32) -> Bool {
  self.below(100) < percent
}
