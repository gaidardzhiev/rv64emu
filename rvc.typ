//RV64 C-extension decompressor ported from gryphus.c decompress()
//decomp(h) -> 32-bit instruction as a non-negative int or 0 for illegal

#let bits(i, hi, lo) = i.bit-rshift(lo).bit-and(calc.pow(2, hi - lo + 1) - 1)
#let sext(v, b) = if v >= calc.pow(2, b - 1) { v - calc.pow(2, b) } else { v }
#let cr(i, s) = i.bit-rshift(s).bit-and(7) + 8
#let enc-r(op, rd, f3, rs1, rs2, f7) = op + rd * 128 + f3 * 4096 + rs1 * 32768 + rs2 * 1048576 + f7 * 33554432
#let enc-i(op, rd, f3, rs1, imm) = op + rd * 128 + f3 * 4096 + rs1 * 32768 + imm.bit-and(0xfff) * 1048576
#let enc-s(op, f3, rs1, rs2, imm) = op + imm.bit-and(0x1f) * 128 + f3 * 4096 + rs1 * 32768 + rs2 * 1048576 + imm.bit-rshift(5).bit-and(0x7f) * 33554432
#let enc-b(op, f3, rs1, rs2, imm) = op + imm.bit-rshift(11).bit-and(1) * 128 + imm.bit-rshift(1).bit-and(0xf) * 256 + f3 * 4096 + rs1 * 32768 + rs2 * 1048576 + imm.bit-rshift(5).bit-and(0x3f) * 33554432 + imm.bit-rshift(12).bit-and(1) * 2147483648
#let enc-j(op, rd, imm) = op + rd * 128 + imm.bit-rshift(12).bit-and(0xff) * 4096 + imm.bit-rshift(11).bit-and(1) * 1048576 + imm.bit-rshift(1).bit-and(0x3ff) * 2097152 + imm.bit-rshift(20).bit-and(1) * 2147483648
#let enc-u(op, rd, imm) = op + rd * 128 + imm.bit-and(0xfffff000)

#let decomp(i) = {
  let rd = bits(i, 11, 7)
  let rs2 = bits(i, 6, 2)
  let f3 = bits(i, 15, 13)
  let b12 = bits(i, 12, 12)
  let q = i.bit-and(3)
  if q == 0 {
    let ls-w = bits(i, 5, 5) * 64 + bits(i, 12, 10) * 8 + bits(i, 6, 6) * 4
    let ls-d = bits(i, 6, 5) * 64 + bits(i, 12, 10) * 8
    if f3 == 0 {
      let imm = bits(i, 10, 7) * 64 + bits(i, 12, 11) * 16 + bits(i, 5, 5) * 8 + bits(i, 6, 6) * 4
      if imm == 0 { 0 } else { enc-i(0x13, cr(i, 2), 0, 2, imm) }
    }
    else if f3 == 2 { enc-i(0x03, cr(i, 2), 2, cr(i, 7), ls-w) }
    else if f3 == 3 { enc-i(0x03, cr(i, 2), 3, cr(i, 7), ls-d) }
    else if f3 == 6 { enc-s(0x23, 2, cr(i, 7), cr(i, 2), ls-w) }
    else if f3 == 7 { enc-s(0x23, 3, cr(i, 7), cr(i, 2), ls-d) }
    else { 0 }
  } else if q == 1 {
    let imm6 = sext(b12 * 32 + rs2, 6)
    if f3 == 0 { enc-i(0x13, rd, 0, rd, imm6) }
    else if f3 == 1 { if rd == 0 { 0 } else { enc-i(0x1b, rd, 0, rd, imm6) } }
    else if f3 == 2 { if rd == 0 { 0 } else { enc-i(0x13, rd, 0, 0, imm6) } }
    else if f3 == 3 {
      if rd == 2 {
        let imm = sext(b12 * 512 + bits(i, 4, 3) * 128 + bits(i, 5, 5) * 64 + bits(i, 2, 2) * 32 + bits(i, 6, 6) * 16, 10)
        if imm == 0 { 0 } else { enc-i(0x13, 2, 0, 2, imm) }
      } else {
        let imm = sext(b12 * 131072 + rs2 * 4096, 18)
        if rd == 0 or imm == 0 { 0 } else { enc-u(0x37, rd, imm) }
      }
    }
    else if f3 == 4 {
      let sub = bits(i, 11, 10)
      if sub == 0 { enc-i(0x13, cr(i, 7), 5, cr(i, 7), b12 * 32 + rs2) }
      else if sub == 1 { enc-i(0x13, cr(i, 7), 5, cr(i, 7), (b12 * 32 + rs2).bit-or(0x20 * 32)) }
      else if sub == 2 { enc-i(0x13, cr(i, 7), 7, cr(i, 7), imm6) }
      else {
        let k = bits(i, 6, 5)
        if b12 == 1 {
          if k == 0 { enc-r(0x3b, cr(i, 7), 0, cr(i, 7), cr(i, 2), 0x20) }
          else if k == 1 { enc-r(0x3b, cr(i, 7), 0, cr(i, 7), cr(i, 2), 0) }
          else { 0 }
        } else {
          if k == 0 { enc-r(0x33, cr(i, 7), 0, cr(i, 7), cr(i, 2), 0x20) }
          else if k == 1 { enc-r(0x33, cr(i, 7), 4, cr(i, 7), cr(i, 2), 0) }
          else if k == 2 { enc-r(0x33, cr(i, 7), 6, cr(i, 7), cr(i, 2), 0) }
          else { enc-r(0x33, cr(i, 7), 7, cr(i, 7), cr(i, 2), 0) }
        }
      }
    }
    else if f3 == 5 {
      let imm = sext(b12 * 2048 + bits(i, 8, 8) * 1024 + bits(i, 10, 9) * 256 + bits(i, 6, 6) * 128 + bits(i, 7, 7) * 64 + bits(i, 2, 2) * 32 + bits(i, 11, 11) * 16 + bits(i, 5, 3) * 2, 12)
      enc-j(0x6f, 0, imm)
    }
    else {
      let imm = sext(b12 * 256 + bits(i, 6, 5) * 64 + bits(i, 2, 2) * 32 + bits(i, 11, 10) * 8 + bits(i, 4, 3) * 2, 9)
      enc-b(0x63, if f3 == 6 { 0 } else { 1 }, cr(i, 7), 0, imm)
    }
  } else if q == 2 {
    if f3 == 0 { if rd == 0 { 0 } else { enc-i(0x13, rd, 1, rd, b12 * 32 + rs2) } }
    else if f3 == 2 { if rd == 0 { 0 } else { enc-i(0x03, rd, 2, 2, bits(i, 3, 2) * 64 + b12 * 32 + bits(i, 6, 4) * 4) } }
    else if f3 == 3 { if rd == 0 { 0 } else { enc-i(0x03, rd, 3, 2, bits(i, 4, 2) * 64 + b12 * 32 + bits(i, 6, 5) * 8) } }
    else if f3 == 4 {
      if b12 == 0 {
        if rs2 == 0 { if rd == 0 { 0 } else { enc-i(0x67, 0, 0, rd, 0) } }
        else { enc-r(0x33, rd, 0, 0, rs2, 0) }
      } else {
        if rs2 == 0 { if rd == 0 { 0x00100073 } else { enc-i(0x67, 1, 0, rd, 0) } }
        else { enc-r(0x33, rd, 0, rd, rs2, 0) }
      }
    }
    else if f3 == 6 { enc-s(0x23, 2, 2, rs2, bits(i, 8, 7) * 64 + bits(i, 12, 9) * 4) }
    else if f3 == 7 { enc-s(0x23, 3, 2, rs2, bits(i, 9, 7) * 64 + bits(i, 12, 10) * 8) }
    else { 0 }
  } else { 0 }
}
