#!/bin/sh

typst eval 'query(<res>).first().value.pc' --in rv64.typ --root . --input bin=image/kernel.bin --input dtb=image/typst.dtb --input initrd=image/rootfs.cpio.gz --input k=1000000
