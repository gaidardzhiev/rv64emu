//wrapping 64-bit arithmetic on Typst's overflow-checked i64
#let M32 = 0xffffffff
#let MIN = -9223372036854775807 - 1
#let LIM = 4611686018427387904
#let B = 0x80000000
#let SCR = 0x80010000

#let sx32(x) = x.bit-and(M32).bit-xor(0x80000000) - 0x80000000
#let ltu(a, b) = a.bit-xor(MIN) < b.bit-xor(MIN)
#let small(a, b) = a < LIM and a > -LIM and b < LIM and b > -LIM

#let add64(a, b) = if small(a, b) { a + b } else {
  let t = a.bit-and(M32) + b.bit-and(M32)
  let hi = sx32(a.bit-rshift(32) + b.bit-rshift(32) + t.bit-rshift(32))
  hi.bit-lshift(32).bit-or(t.bit-and(M32))
}
#let sub64(a, b) = if small(a, b) { a - b } else {
  let t = a.bit-and(M32) - b.bit-and(M32)
  let hi = sx32(a.bit-rshift(32) - b.bit-rshift(32) + t.bit-rshift(32))
  hi.bit-lshift(32).bit-or(t.bit-and(M32))
}

//16-bit limb schoolbook multiply
#let limbs(a) = (a.bit-and(0xffff), a.bit-rshift(16).bit-and(0xffff), a.bit-rshift(32).bit-and(0xffff), a.bit-rshift(48).bit-and(0xffff))
#let mulcols(a, b) = {
  let x = limbs(a)
  let y = limbs(b)
  (
    x.at(0) * y.at(0),
    x.at(0) * y.at(1) + x.at(1) * y.at(0),
    x.at(0) * y.at(2) + x.at(1) * y.at(1) + x.at(2) * y.at(0),
    x.at(0) * y.at(3) + x.at(1) * y.at(2) + x.at(2) * y.at(1) + x.at(3) * y.at(0),
    x.at(1) * y.at(3) + x.at(2) * y.at(2) + x.at(3) * y.at(1),
    x.at(2) * y.at(3) + x.at(3) * y.at(2),
    x.at(3) * y.at(3),
  )
}
#let mulprop(c) = {
  let r = ()
  let k = 0
  for v in c {
    let t = v + k
    r.push(t.bit-and(0xffff))
    k = t.bit-rshift(16)
  }
  r.push(k.bit-and(0xffff))
  r
}
#let pack4(r, o) = r.at(o).bit-or(r.at(o + 1).bit-lshift(16)).bit-or(r.at(o + 2).bit-lshift(32)).bit-or(r.at(o + 3).bit-lshift(48))
#let mul64(a, b) = if a < 2147483648 and a > -2147483648 and b < 2147483648 and b > -2147483648 { a * b } else { pack4(mulprop(mulcols(a, b)), 0) }
#let mulhu(a, b) = pack4(mulprop(mulcols(a, b)), 4)
#let mulh(a, b) = sub64(sub64(mulhu(a, b), if a < 0 { b } else { 0 }), if b < 0 { a } else { 0 })
#let mulhsu(a, b) = sub64(mulhu(a, b), if a < 0 { b } else { 0 })

//division by RISC-V rules; calc.quo floors, so truncate by hand...
#let tq(x, y) = {
  let q = calc.quo(calc.abs(x), calc.abs(y))
  if (x < 0) != (y < 0) { -q } else { q }
}
#let divs(a, b) = {
  if b == 0 { -1 }
  else if a == MIN and b == -1 { MIN }
  else if b == MIN { if a == MIN { 1 } else { 0 } }
  else if a == MIN {
    let ab = calc.abs(b)
    let q1 = calc.quo(calc.abs(a + ab), ab)
    if b > 0 { -q1 - 1 } else { q1 + 1 }
  }
  else { tq(a, b) }
}
#let rems(a, b) = {
  if b == 0 { a }
  else if a == MIN and b == -1 { 0 }
  else if b == MIN { if a == MIN { 0 } else { a } }
  else if a == MIN {
    let ab = calc.abs(b)
    let m = calc.abs(a + ab)
    -(m - calc.quo(m, ab) * ab)
  }
  else { a - tq(a, b) * b }
}
#let divu(a, b) = {
  if b == 0 { -1 }
  else if b < 0 { if ltu(a, b) { 0 } else { 1 } }
  else if a >= 0 { calc.quo(a, b) }
  else {
    let q = calc.quo(a.bit-rshift(1, logical: true), b).bit-lshift(1)
    let r = sub64(a, mul64(q, b))
    if ltu(r, b) { q } else { add64(q, 1) }
  }
}
#let remu(a, b) = {
  if b == 0 { a }
  else if b < 0 { if ltu(a, b) { a } else { sub64(a, b) } }
  else if a >= 0 { a - calc.quo(a, b) * b }
  else { sub64(a, mul64(divu(a, b), b)) }
}
#let divw(a, b) = {
  let x = sx32(a)
  let y = sx32(b)
  if y == 0 { -1 } else if x == -2147483648 and y == -1 { x } else { sx32(tq(x, y)) }
}
#let remw(a, b) = {
  let x = sx32(a)
  let y = sx32(b)
  if y == 0 { x } else if x == -2147483648 and y == -1 { 0 } else { sx32(x - tq(x, y) * y) }
}
#let divuw(a, b) = {
  let x = a.bit-and(M32)
  let y = b.bit-and(M32)
  if y == 0 { -1 } else { sx32(calc.quo(x, y)) }
}
#let remuw(a, b) = {
  let x = a.bit-and(M32)
  let y = b.bit-and(M32)
  if y == 0 { sx32(x) } else { sx32(x - calc.quo(x, y) * y) }
}
