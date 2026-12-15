// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

// Low-level WebAssembly linear memory load/store primitives used by the
// WasmGC staging buffer to transfer bulk Float64 / Float32 / Int32 arrays
// between JavaScript and MoonBit with O(N / 32768) boundary crossings.

///|
extern "wasm" fn mem_load_f64(addr : Int32) -> Double =
  #|(func (param $addr i32) (result f64)
  #|  local.get $addr
  #|  f64.load)

///|
extern "wasm" fn mem_load_f32(addr : Int32) -> Double =
  #|(func (param $addr i32) (result f64)
  #|  local.get $addr
  #|  f32.load
  #|  f64.promote_f32)

///|
extern "wasm" fn mem_store_f64(addr : Int32, val : Double) -> Unit =
  #|(func (param $addr i32) (param $val f64)
  #|  local.get $addr
  #|  local.get $val
  #|  f64.store)

///|
extern "wasm" fn mem_store_i32(addr : Int32, val : Int32) -> Unit =
  #|(func (param $addr i32) (param $val i32)
  #|  local.get $addr
  #|  local.get $val
  #|  i32.store)

///|
extern "wasm" fn mem_grow_pages(delta : Int32) -> Int32 =
  #|(func (param $delta i32) (result i32)
  #|  local.get $delta
  #|  memory.grow)
