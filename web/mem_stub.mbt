// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

// Non-WASM stubs so `moon check --target all` passes on JS and Native targets.

///|
fn mem_load_f64(_addr : Int32) -> Double {
  0.0
}

///|
fn mem_load_f32(_addr : Int32) -> Double {
  0.0
}

///|
fn mem_store_f64(_addr : Int32, _val : Double) -> Unit {
  ()
}

///|
fn mem_store_i32(_addr : Int32, _val : Int32) -> Unit {
  ()
}

///|
fn mem_grow_pages(_delta : Int32) -> Int32 {
  -1
}
