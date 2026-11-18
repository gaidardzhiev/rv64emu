//RV64IMAC M/U-mode core CSRs traps CLINT UART  PLIC
//sparse paged RAM backed lazily by the image files
//first stage plain interpreter for correctness
//inputs: bin=<kernel image @0x80000000> dtb=<@0x80800000> initrd=<@0x81000000>
//         k=<max step() calls>  ram=<bytes>  skip=1 (wfi skips time)  keys=<uart input text>
#import "rvc.typ": decomp
#import "alu64.typ": *
#let inp(k, d) = sys.inputs.at(k, default: d)
#let K = int(inp("k", "100000"))
#let RAMSZ = int(inp("ram", "268435456"))
#let NP = calc.quo(RAMSZ, 4096)
#let RAMTOP = B + RAMSZ
#let SKIP = inp("skip", "0") == "1"
#let MISA = MIN + 0x1105

//immutable image sources, later ones override earlier ones
#let srcs = {
  let s = ()
  if inp("bin", "") != "" { s.push((B, read(inp("bin", ""), encoding: none))) }
  if inp("dtb", "") != "" { s.push((B + 0x800000, read(inp("dtb", ""), encoding: none))) }
  if inp("initrd", "") != "" { s.push((B + 0x1000000, read(inp("initrd", ""), encoding: none))) }
  s
}
#let basew(a) = {
  let r = 0
  for (lo, bs) in srcs {
    if a >= lo and a < lo + bs.len() {
      let o = a - lo
      r = int.from-bytes(bs.slice(o, calc.min(bs.len(), o + 4)), endian: "little", signed: false)
    }
  }
  r
}
#let mkpage(p) = {
  let base = B + p * 4096
  range(1024).map(j => basew(base + 4 * j))
}
#let spieces(ea, sz, b) = {
  let r = ()
  if sz == 8 and ea.bit-and(3) == 0 {
    r = ((ea, M32, b.bit-and(M32)), (ea + 4, M32, b.bit-rshift(32).bit-and(M32)))
  } else if sz == 4 and ea.bit-and(3) == 0 {
    r = ((ea, M32, b.bit-and(M32)),)
  } else if (sz == 2 and ea.bit-and(1) == 0) or sz == 1 {
    let m = if sz == 1 { 0xff } else { 0xffff }
    let sh = ea.bit-and(3) * 8
    r = ((ea.bit-and(-4), m.bit-lshift(sh), b.bit-and(m).bit-lshift(sh)),)
  } else {
    for j in range(sz) {
      let e = ea + j
      let s = 8 * e.bit-and(3)
      r.push((e.bit-and(-4), 0xff.bit-lshift(s), b.bit-rshift(8 * j).bit-and(0xff).bit-lshift(s)))
    }
  }
  r
}

#let ismmio(a) = (a >= 0x10000000 and a < 0x10000100) or (a >= 0x2000000 and a < 0x2010000) or (a >= 0xc000000 and a < 0x10000000)
#let dtick(steps, tadj, mtcmp, msip, mip, pb) = {
  let mtime = steps + tadj
  let m = if not ltu(mtime, mtcmp) { mip.bit-or(0x80) } else { mip.bit-and(-129) }
  m = if msip != 0 { m.bit-or(8) } else { m.bit-and(-9) }
  m = if pb { m.bit-or(0x800) } else { m.bit-and(-2049) }
  (mtime, m)
}
#let pbest(ier, avail, pcl, pen, p10, pth) = ((ier.bit-and(1) != 0 and avail) or ier.bit-and(2) != 0) and pcl.bit-and(1024) == 0 and pen.bit-and(1024) != 0 and p10 > pth
#let amoop(f5, o, v, len) = {
  let so = if len == 4 { sx32(o) } else { o }
  let sv = if len == 4 { sx32(v) } else { v }
  let ult = if len == 4 { o.bit-and(M32) < v.bit-and(M32) } else { ltu(o, v) }
  if f5 == 0 { add64(o, v) } else if f5 == 1 { v } else if f5 == 4 { o.bit-xor(v) }
  else if f5 == 8 { o.bit-or(v) } else if f5 == 0xc { o.bit-and(v) }
  else if f5 == 0x10 { if so < sv { o } else { v } } else if f5 == 0x14 { if so < sv { v } else { o } }
  else if f5 == 0x18 { if ult { o } else { v } } else { if ult { v } else { o } }
}
#let amovalid(f5) = f5 in (0, 1, 4, 8, 0xc, 0x10, 0x14, 0x18, 0x1c)

#let run() = {
  let pages = (none,) * NP
  let dirty = (false,) * NP
  let regs = (0,) * 32
  if inp("dtb", "") != "" { regs.at(11) = B + 0x800000 }
  let pc = B
  let steps = 0
  let tadj = 0
  let priv = 3
  let mstatus = 0
  let mie = 0
  let mip = 0
  let mepc = 0
  let mcause = 0
  let mtvec = 0
  let mscratch = 0
  let mtval = 0
  let lrv = 0
  let lra = 0
  let lrval = 0
  let mtime = 0
  let mtcmp = 0
  let msip = 0
  let u_ier = 0
  let u_lcr = 0
  let u_mcr = 0
  let u_scr = 0
  let u_dll = 0
  let u_dlm = 0
  let inq = array(bytes(inp("keys", "")))
  let ihead = 0
  let prio = (0,) * 32
  let pen = 0
  let pth = 0
  let pcl = 0
  let uout = ()
  let status = "run"
  let retval = 0
  let fcause = 0
  let faddr = 0
  let fpc = 0
  for _ in range(K) {
    let tc = none
    let tv = 0
    let fatal = none
    let wrs = ()
    let rdv = none
    let rd = 0
    let npc = pc
    let avail = ihead < inq.len()
    //device tick and interrupt check
    if steps.bit-and(63) == 0 {
      (mtime, mip) = dtick(steps, tadj, mtcmp, msip, mip, pbest(u_ier, avail, pcl, pen, prio.at(10), pth))
      if not (priv == 3 and mstatus.bit-and(8) == 0) {
        let p = mip.bit-and(mie)
        if p != 0 {
          if p.bit-and(0x800) != 0 { tc = MIN + 11 } else if p.bit-and(8) != 0 { tc = MIN + 3 } else if p.bit-and(0x80) != 0 { tc = MIN + 7 }
        }
      }
    }
    if tc == none {
      if pc.bit-and(1) != 0 { tc = 0; tv = pc }
      else if pc < B or pc > RAMTOP - 2 { tc = 1; tv = pc }
      else {
        let pgi = (pc - B).bit-rshift(12)
        if pages.at(pgi) == none { pages.at(pgi) = mkpage(pgi) }
        let w0 = pages.at(pgi).at((pc - B).bit-rshift(2).bit-and(1023))
        let lo = w0.bit-rshift(pc.bit-and(2) * 8).bit-and(0xffff)
        let w = 0
        if lo.bit-and(3) == 3 {
          if pc > RAMTOP - 4 { tc = 1; tv = pc }
          else {
            w = if pc.bit-and(2) == 0 { w0 } else {
              let pgj = (pc + 2 - B).bit-rshift(12)
              if pages.at(pgj) == none { pages.at(pgj) = mkpage(pgj) }
              w0.bit-rshift(16).bit-or(pages.at(pgj).at((pc + 2 - B).bit-rshift(2).bit-and(1023)).bit-and(0xffff).bit-lshift(16))
            }
            npc = pc + 4
          }
        } else {
          w = decomp(lo)
          npc = pc + 2
          if w == 0 { tc = 2; tv = lo }
        }
        if tc == none {
          steps += 1
          let op = w.bit-and(0x7f)
          rd = w.bit-rshift(7).bit-and(31)
          let f3 = w.bit-rshift(12).bit-and(7)
          let rs1 = w.bit-rshift(15).bit-and(31)
          let rs2 = w.bit-rshift(20).bit-and(31)
          let f7 = w.bit-rshift(25)
          let a = regs.at(rs1)
          let b = regs.at(rs2)
          let immi = w.bit-rshift(20)
          if immi >= 2048 { immi -= 4096 }
          if op == 0x37 { rdv = sx32(w.bit-and(0xfffff000)) }
          else if op == 0x17 { rdv = add64(pc, sx32(w.bit-and(0xfffff000))) }
          else if op == 0x6f {
            let imm = w.bit-rshift(31) * 1048576 + w.bit-rshift(12).bit-and(255) * 4096 + w.bit-rshift(20).bit-and(1) * 2048 + w.bit-rshift(21).bit-and(1023) * 2
            if imm >= 1048576 { imm -= 2097152 }
            rdv = npc
            npc = pc + imm
          }
          else if op == 0x67 {
            if f3 != 0 { tc = 2; tv = w } else {
              let t = add64(a, immi).bit-and(-2)
              rdv = npc
              npc = t
            }
          }
          else if op == 0x63 {
            let imm = w.bit-rshift(31) * 4096 + w.bit-rshift(7).bit-and(1) * 2048 + w.bit-rshift(25).bit-and(63) * 32 + w.bit-rshift(8).bit-and(15) * 2
            if imm >= 4096 { imm -= 8192 }
            let t = if f3 == 0 { a == b } else if f3 == 1 { a != b }
              else if f3 == 4 { a < b } else if f3 == 5 { a >= b }
              else if f3 == 6 { ltu(a, b) } else if f3 == 7 { not ltu(a, b) } else { none }
            if t == none { tc = 2; tv = w } else if t { npc = pc + imm }
          }
          else if op == 0x03 {
            if f3 == 7 { tc = 2; tv = w } else {
              let sz = if f3.bit-and(3) == 0 { 1 } else if f3.bit-and(3) == 1 { 2 } else if f3.bit-and(3) == 2 { 4 } else { 8 }
              let ea = add64(a, immi)
              let v = 0
              let ok = false
              if ea >= B and ea <= RAMTOP - sz {
                ok = true
                let rw = ea - B
                let pgi = rw.bit-rshift(12)
                if pages.at(pgi) == none { pages.at(pgi) = mkpage(pgi) }
                let lw0 = pages.at(pgi).at(rw.bit-rshift(2).bit-and(1023))
                if sz == 8 and ea.bit-and(3) == 0 {
                  let pgj = (rw + 4).bit-rshift(12)
                  if pages.at(pgj) == none { pages.at(pgj) = mkpage(pgj) }
                  v = sx32(pages.at(pgj).at((rw + 4).bit-rshift(2).bit-and(1023))).bit-lshift(32).bit-or(lw0)
                }
                else if sz == 4 and ea.bit-and(3) == 0 { v = lw0 }
                else if (sz == 2 and ea.bit-and(1) == 0) or sz == 1 {
                  v = lw0.bit-rshift(ea.bit-and(3) * 8).bit-and(if sz == 1 { 0xff } else { 0xffff })
                }
                else {
                  for j in range(sz) {
                    let e = rw + j
                    let pgj = e.bit-rshift(12)
                    if pages.at(pgj) == none { pages.at(pgj) = mkpage(pgj) }
                    v = v.bit-or(pages.at(pgj).at(e.bit-rshift(2).bit-and(1023)).bit-rshift(8 * e.bit-and(3)).bit-and(0xff).bit-lshift(8 * j))
                  }
                }
                if f3 == 0 { v = v.bit-xor(0x80) - 0x80 }
                else if f3 == 1 { v = v.bit-xor(0x8000) - 0x8000 }
                else if f3 == 2 { v = sx32(v) }
              } else if ismmio(ea) {
                ok = true
                let w = 0
                if ea >= 0x10000000 and ea < 0x10000100 {
                  let o = ea - 0x10000000
                  if o == 0 {
                    if u_lcr.bit-and(0x80) != 0 { w = u_dll } else if avail { w = inq.at(ihead); ihead += 1 }
                  }
                  else if o == 1 { w = if u_lcr.bit-and(0x80) != 0 { u_dlm } else { u_ier } }
                  else if o == 2 { w = if u_ier.bit-and(1) != 0 and avail { 0xc4 } else if u_ier.bit-and(2) != 0 { 0xc2 } else { 0xc1 } }
                  else if o == 3 { w = u_lcr }
                  else if o == 4 { w = u_mcr }
                  else if o == 5 { w = if avail { 0x61 } else { 0x60 } }
                  else if o == 6 { w = 0xb0 }
                  else if o == 7 { w = u_scr }
                } else if ea >= 0x2000000 and ea < 0x2010000 {
                  let o = ea - 0x2000000
                  let len = if f3 == 3 { 8 } else if f3.bit-and(3) == 0 { 1 } else if f3.bit-and(3) == 1 { 2 } else { 4 }
                  if o < 2048 { w = if o.bit-rshift(2) >= 1 { 0 } else { msip } }
                  else if o >= 0x4000 and o < 0x5000 {
                    if (o - 0x4000).bit-rshift(3) < 1 {
                      w = if len == 4 and (o - 0x4000).bit-and(4) != 0 { mtcmp.bit-rshift(32, logical: true) } else { mtcmp }
                    }
                  }
                  else if o >= 0xbff8 and o < 0xc000 {
                    w = if len == 4 and o != 0xbff8 { mtime.bit-rshift(32, logical: true) } else { mtime }
                  }
                } else {
                  let o = ea - 0xc000000
                  if o < 0x1000 { let r = o.bit-rshift(2); if r < 32 { w = prio.at(r) } }
                  else if o < 0x2000 { if o == 0x1000 { w = if pbest(u_ier, avail, 0, 0x400, 1, 0) and pcl.bit-and(1024) == 0 { 1024 } else { 0 } } }
                  else if o < 0x200000 { if (o - 0x2000).bit-and(0x7f) == 0 and (o - 0x2000).bit-rshift(7) < 1 { w = pen } }
                  else {
                    let c = (o - 0x200000).bit-rshift(12)
                    let r = (o - 0x200000).bit-and(0xfff)
                    if c < 1 {
                      if r == 0 { w = pth }
                      else if r == 4 {
                        if pbest(u_ier, avail, pcl, pen, prio.at(10), pth) { pcl = pcl.bit-or(1024); w = 10 }
                      }
                    }
                  }
                }
                v = if f3 == 0 { sub64(w.bit-xor(0x80), 0x80) } else if f3 == 1 { sub64(w.bit-xor(0x8000), 0x8000) }
                  else if f3 == 2 { sub64(w.bit-xor(0x80000000), 0x80000000) } else { w }
              }
              if ok { rdv = v } else { tc = 5; tv = ea }
            }
          }
          else if op == 0x23 {
            let imm = f7 * 32 + rd
            if imm >= 2048 { imm -= 4096 }
            let ea = add64(a, imm)
            if ea == 0x100000 { retval = regs.at(10); status = "exit" }
            else if f3 > 3 { tc = 2; tv = w }
            else {
              let sz = if f3 == 0 { 1 } else if f3 == 1 { 2 } else if f3 == 2 { 4 } else { 8 }
              if ea >= B and ea <= RAMTOP - sz { wrs = spieces(ea, sz, b) }
              else if ismmio(ea) {
                if ea >= 0x10000000 and ea < 0x10000100 {
                  let o = ea - 0x10000000
                  let dl = u_lcr.bit-and(0x80) != 0
                  if o == 0 { if dl { u_dll = b.bit-and(0xff) } else { uout.push(b.bit-and(0xff)) } }
                  else if o == 1 { if dl { u_dlm = b.bit-and(0xff) } else { u_ier = b.bit-and(0xf) } }
                  else if o == 3 { u_lcr = b.bit-and(0xff) }
                  else if o == 4 { u_mcr = b.bit-and(0xff) }
                  else if o == 7 { u_scr = b.bit-and(0xff) }
                } else if ea >= 0x2000000 and ea < 0x2010000 {
                  let o = ea - 0x2000000
                  if o < 2048 { if o.bit-rshift(2) < 1 { msip = b.bit-and(1) } }
                  else if o >= 0x4000 and o < 0x5000 {
                    if (o - 0x4000).bit-rshift(3) < 1 {
                      if sz == 4 {
                        mtcmp = if (o - 0x4000).bit-and(4) != 0 { mtcmp.bit-and(M32).bit-or(b.bit-lshift(32)) } else { mtcmp.bit-and(-4294967296).bit-or(b.bit-and(M32)) }
                      } else { mtcmp = b }
                    }
                  }
                  else if o >= 0xbff8 and o < 0xc000 {
                    if sz == 4 {
                      mtime = if o != 0xbff8 { mtime.bit-and(M32).bit-or(b.bit-lshift(32)) } else { mtime.bit-and(-4294967296).bit-or(b.bit-and(M32)) }
                    } else { mtime = b }
                  }
                } else {
                  let o = ea - 0xc000000
                  if o < 0x1000 { let r = o.bit-rshift(2); if r != 0 and r < 32 { prio.at(r) = b.bit-and(7) } }
                  else if o >= 0x2000 and o < 0x200000 {
                    if (o - 0x2000).bit-and(0x7f) == 0 and (o - 0x2000).bit-rshift(7) < 1 { pen = b.bit-and(M32) }
                  }
                  else if o >= 0x200000 {
                    let c = (o - 0x200000).bit-rshift(12)
                    let r = (o - 0x200000).bit-and(0xfff)
                    if c < 1 {
                      if r == 0 { pth = b.bit-and(M32) }
                      else if r == 4 {
                        let s = b.bit-and(M32)
                        if s != 0 and s < 32 { pcl = pcl.bit-and(M32.bit-xor(1.bit-lshift(s))) }
                      }
                    }
                  }
                }
              }
              else { tc = 7; tv = ea }
            }
          }
          else if op == 0x13 {
            let sh = immi.bit-and(63)
            let top = w.bit-rshift(26)
            if f3 == 0 { rdv = add64(a, immi) }
            else if f3 == 1 { if top != 0 { tc = 2; tv = w } else { rdv = a.bit-lshift(sh) } }
            else if f3 == 2 { rdv = if a < immi { 1 } else { 0 } }
            else if f3 == 3 { rdv = if ltu(a, immi) { 1 } else { 0 } }
            else if f3 == 4 { rdv = a.bit-xor(immi) }
            else if f3 == 5 {
              if top == 0x10 { rdv = a.bit-rshift(sh) }
              else if top == 0 { rdv = a.bit-rshift(sh, logical: true) }
              else { tc = 2; tv = w }
            }
            else if f3 == 6 { rdv = a.bit-or(immi) }
            else { rdv = a.bit-and(immi) }
          }
          else if op == 0x1b {
            let sh = immi.bit-and(31)
            if f3 == 0 { rdv = sx32(a.bit-and(M32) + immi) }
            else if f3 == 1 { if f7 != 0 { tc = 2; tv = w } else { rdv = sx32(a.bit-lshift(sh)) } }
            else if f3 == 5 {
              if f7 == 0x20 { rdv = sx32(a).bit-rshift(sh) }
              else if f7 == 0 { rdv = sx32(a.bit-and(M32).bit-rshift(sh)) }
              else { tc = 2; tv = w }
            }
            else { tc = 2; tv = w }
          }
          else if op == 0x33 {
            let sh = b.bit-and(63)
            if f7 == 1 {
              rdv = if f3 == 0 { mul64(a, b) } else if f3 == 1 { mulh(a, b) } else if f3 == 2 { mulhsu(a, b) }
                else if f3 == 3 { mulhu(a, b) } else if f3 == 4 { divs(a, b) } else if f3 == 5 { divu(a, b) }
                else if f3 == 6 { rems(a, b) } else { remu(a, b) }
            }
            else if f7 != 0 and f7 != 0x20 { tc = 2; tv = w }
            else if f3 == 0 { rdv = if f7 == 0x20 { sub64(a, b) } else { add64(a, b) } }
            else if f3 == 1 { rdv = a.bit-lshift(sh) }
            else if f3 == 2 { rdv = if a < b { 1 } else { 0 } }
            else if f3 == 3 { rdv = if ltu(a, b) { 1 } else { 0 } }
            else if f3 == 4 { rdv = a.bit-xor(b) }
            else if f3 == 5 { rdv = if f7 == 0x20 { a.bit-rshift(sh) } else { a.bit-rshift(sh, logical: true) } }
            else if f3 == 6 { rdv = a.bit-or(b) }
            else { rdv = a.bit-and(b) }
          }
          else if op == 0x3b {
            let sh = b.bit-and(31)
            if f7 == 1 {
              if f3 == 0 { rdv = sx32(mul64(a, b)) }
              else if f3 == 4 { rdv = divw(a, b) }
              else if f3 == 5 { rdv = divuw(a, b) }
              else if f3 == 6 { rdv = remw(a, b) }
              else if f3 == 7 { rdv = remuw(a, b) }
              else { tc = 2; tv = w }
            }
            else if f7 != 0 and f7 != 0x20 { tc = 2; tv = w }
            else if f3 == 0 { rdv = if f7 == 0x20 { sx32(a.bit-and(M32) - b.bit-and(M32)) } else { sx32(a.bit-and(M32) + b.bit-and(M32)) } }
            else if f3 == 1 { rdv = sx32(a.bit-lshift(sh)) }
            else if f3 == 5 { rdv = if f7 == 0x20 { sx32(a).bit-rshift(sh) } else { sx32(a.bit-and(M32).bit-rshift(sh)) } }
            else { tc = 2; tv = w }
          }
          else if op == 0x2f {
            let f5 = w.bit-rshift(27)
            if f3 != 2 and f3 != 3 { tc = 2; tv = w }
            else {
              let len = if f3 == 2 { 4 } else { 8 }
              let ad = a
              if ad.bit-and(len - 1) != 0 { tc = 6; tv = ad }
              else if not (ad >= B and ad <= RAMTOP - len) {
                if ismmio(ad) { fatal = "mmio"; fcause = if f5 == 2 { 5 } else { 7 }; faddr = ad }
                else { tc = if f5 == 2 { 5 } else { 7 }; tv = ad }
              }
              else {
                let rw = ad - B
                let pgi = rw.bit-rshift(12)
                if pages.at(pgi) == none { pages.at(pgi) = mkpage(pgi) }
                let orig = pages.at(pgi).at(rw.bit-rshift(2).bit-and(1023))
                if len == 8 {
                  let pgj = (rw + 4).bit-rshift(12)
                  if pages.at(pgj) == none { pages.at(pgj) = mkpage(pgj) }
                  orig = sx32(pages.at(pgj).at((rw + 4).bit-rshift(2).bit-and(1023))).bit-lshift(32).bit-or(orig)
                }
                if f5 == 2 {
                  if rs2 != 0 { tc = 2; tv = w }
                  else {
                    lrv = 1
                    lra = ad
                    lrval = orig
                    rdv = if len == 4 { sx32(orig) } else { orig }
                  }
                }
                else if f5 == 3 {
                  if lrv == 0 or lra != ad { lrv = 0; rdv = 1 }
                  else {
                    lrv = 0
                    let eq = if len == 4 { orig == lrval.bit-and(M32) } else { orig == lrval }
                    if eq { wrs = spieces(ad, len, b) }
                    rdv = if eq { 0 } else { 1 }
                  }
                }
                else if not amovalid(f5) { tc = 2; tv = w }
                else {
                  wrs = spieces(ad, len, amoop(f5, orig, b, len))
                  lrv = 0
                  rdv = if len == 4 { sx32(orig) } else { orig }
                }
              }
            }
          }
          else if op == 0x0f { }
          else if op == 0x73 {
            if f3 == 0 {
              if w == 0x73 { tc = if priv == 3 { 11 } else { 8 }; tv = 0 }
              else if w == 0x100073 { tc = 3; tv = pc }
              else if w == 0x30200073 {
                if priv != 3 { tc = 2; tv = w } else {
                  priv = mstatus.bit-and(0x1800).bit-rshift(11)
                  let s = mstatus.bit-and(-9)
                  if s.bit-and(0x80) != 0 { s = s.bit-or(8) }
                  mstatus = s.bit-or(0x80).bit-and(-6145)
                  npc = mepc
                }
              }
              else if w == 0x10500073 {
                if SKIP and mip.bit-and(mie) == 0 and mie.bit-and(0x80) != 0 {
                  let nowt = steps + tadj
                  if ltu(nowt, mtcmp) { tadj += mtcmp - nowt }
                }
              }
              else if w.bit-and(0xfe007fff) == 0x12000073 { }
              else { tc = 2; tv = w }
            }
            else if f3 == 4 or priv != 3 { tc = 2; tv = w }
            else {
              let c = w.bit-rshift(20)
              let src = if f3.bit-and(4) != 0 { rs1 } else { a }
              let old = 0
              if c == 0x300 { old = mstatus }
              else if c == 0x301 { old = MISA }
              else if c == 0x304 { old = mie }
              else if c == 0x305 { old = mtvec }
              else if c == 0x340 { old = mscratch }
              else if c == 0x341 { old = mepc }
              else if c == 0x342 { old = mcause }
              else if c == 0x343 { old = mtval }
              else if c == 0x344 {
                (mtime, mip) = dtick(steps, tadj, mtcmp, msip, mip, pbest(u_ier, avail, pcl, pen, prio.at(10), pth))
                old = mip
              }
              else if c in (0xb00, 0xc00, 0xb02, 0xc02) { old = steps }
              else if c == 0xc01 { old = mtime }
              let nv = none
              let m1 = f3.bit-and(3)
              if m1 == 1 { nv = src }
              else if m1 == 2 { if rs1 != 0 { nv = old.bit-or(src) } }
              else if m1 == 3 { if rs1 != 0 { nv = old.bit-and(src.bit-xor(-1)) } }
              if nv != none {
                if c == 0x300 { mstatus = nv.bit-and(0x1888) }
                else if c == 0x304 { mie = nv.bit-and(0x888) }
                else if c == 0x305 { mtvec = nv }
                else if c == 0x340 { mscratch = nv }
                else if c == 0x341 { mepc = nv.bit-and(-2) }
                else if c == 0x342 { mcause = nv }
                else if c == 0x343 { mtval = nv }
              }
              rdv = old
            }
          }
          else { tc = 2; tv = w }
        }
      }
    }
    //crommit
    if fatal != none {
      status = fatal
      fcause = fcause
      fpc = pc
      break
    }
    if tc == none {
      for (wa, mk, vv) in wrs {
        let o = wa - B
        let p = o.bit-rshift(12)
        if pages.at(p) == none { pages.at(p) = mkpage(p) }
        dirty.at(p) = true
        let ix = o.bit-rshift(2).bit-and(1023)
        let old = pages.at(p).at(ix)
        pages.at(p).at(ix) = old.bit-and(M32.bit-xor(mk)).bit-or(vv)
      }
      if rdv != none and rd != 0 { regs.at(rd) = rdv }
      pc = npc
      if status != "run" { break }
    } else {
      if mtvec == 0 { status = "nohandler"; fcause = tc; faddr = tv; fpc = pc; break }
      mepc = pc
      mcause = tc
      mtval = tv
      let s = mstatus.bit-and(-129)
      if mstatus.bit-and(8) != 0 { s = s.bit-or(0x80) }
      s = s.bit-and(-9).bit-and(-6145).bit-or(priv * 2048)
      mstatus = s
      priv = 3
      let base = mtvec.bit-and(-4)
      if mtvec.bit-and(3) == 1 and tc < 0 { base += 4 * tc.bit-and(0xff) }
      pc = base
    }
  }
  let dump = ()
  let sp = (SCR - B).bit-rshift(12)
  for i in range(1024) { dump.push(if pages.at(sp) == none { basew(SCR + 4 * i) } else { pages.at(sp).at(i) }) }
  let chg = ()
  for (p, d) in dirty.enumerate() {
    if d and pages.at(p) != mkpage(p) {
      let cs = 0
      for (i, wv) in pages.at(p).enumerate() { cs += wv * (i + 1) }
      chg.push((p, cs))
    }
  }
  let ndirty = 0
  for d in dirty { if d { ndirty += 1 } }
  (pc: pc, steps: steps, regs: regs, status: status, retval: retval, priv: priv,
   mstatus: mstatus, mie: mie, mip: mip, mepc: mepc, mcause: mcause, mtval: mtval, mtvec: mtvec,
   mscratch: mscratch, mtime: mtime, mtcmp: mtcmp, fcause: fcause, faddr: faddr, fpc: fpc,
   mem: dump, dirty: ndirty, chg: chg,
   out: uout.map(c => str.from-unicode(c)).join(default: ""))
}
#let res = run()
#metadata(res) <res>
#raw(repr(res.status) + " " + str(res.steps))
