/*
 * Copyright (C) 2026 Ivan Gaydardzhiev
 * Licensed under the GPL-3.0-only
 */

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define FDT_MAGIC 0xd00dfeedu
#define FDT_BEGIN_NODE 1u
#define FDT_END_NODE 2u
#define FDT_PROP 3u
#define FDT_END 9u
#define FDT_VERSION 17u
#define FDT_COMPAT 16u

#define STRUCT_MAX (1u<<20)
#define STRINGS_MAX (1u<<16)

#define UART_BASE 0x10000000ull
#define UART_SIZE 0x100ull
#define CLINT_BASE 0x02000000ull
#define CLINT_SIZE 0x10000ull
#define PLIC_BASE 0x0c000000ull
#define PLIC_SIZE 0x04000000ull
#define PLIC_NDEV 31u
#define UART_IRQ 10u
#define RAM_BASE 0x80000000ull
#define TIMEBASE 10000000u
#define UART_CLOCK 3686400u

static uint8_t sbuf[STRUCT_MAX];

static uint32_t slen;

static char tbuf[STRINGS_MAX];

static uint32_t tlen;

static void die(const char *s) {
	fprintf(stderr,"mkdtb: %s\n",s);
	exit(1);
}

static void w8(uint8_t v) {
	if (slen>=STRUCT_MAX)
		die("struct block overflow");
	sbuf[slen++]=v;
}

static void w32(uint32_t v) {
	w8((uint8_t)(v>>24));
	w8((uint8_t)(v>>16));
	w8((uint8_t)(v>>8));
	w8((uint8_t)v);
}

static void w64(uint64_t v) {
	w32((uint32_t)(v>>32));
	w32((uint32_t)v);
}

static void pad(void) {
	while (slen&3)
		w8(0);
}

static uint32_t sref(const char *s) {
	uint32_t i,n;
	n=(uint32_t)strlen(s)+1;
	for (i=0;i+n<=tlen;i++)
		if (!memcmp(tbuf+i,s,n))
			return i;
	if (tlen+n>STRINGS_MAX)
		die("strings block overflow");
	memcpy(tbuf+tlen,s,n);
	i=tlen;
	tlen+=n;
	return i;
}

static void begin(const char *name) {
	uint32_t i,n;
	w32(FDT_BEGIN_NODE);
	n=(uint32_t)strlen(name)+1;
	for (i=0;i<n;i++)
		w8((uint8_t)name[i]);
	pad();
}

static void end(void) {
	w32(FDT_END_NODE);
}

static void phead(const char *name,uint32_t n) {
	w32(FDT_PROP);
	w32(n);
	w32(sref(name));
}

static void pempty(const char *name) {
	phead(name,0);
}

static void p32(const char *name,uint32_t v) {
	phead(name,4);
	w32(v);
}

static void p64(const char *name,uint64_t v) {
	phead(name,8);
	w64(v);
}

static void preg(const char *name,uint64_t a,uint64_t s) {
	phead(name,16);
	w64(a);
	w64(s);
}

static void pstr(const char *name,const char *v) {
	uint32_t i,n;
	n=(uint32_t)strlen(v)+1;
	phead(name,n);
	for (i=0;i<n;i++)
		w8((uint8_t)v[i]);
	pad();
}

static void pstr2(const char *name,const char *a,const char *b) {
	uint32_t i,na,nb;
	na=(uint32_t)strlen(a)+1;
	nb=(uint32_t)strlen(b)+1;
	phead(name,na+nb);
	for (i=0;i<na;i++)
		w8((uint8_t)a[i]);
	for (i=0;i<nb;i++)
		w8((uint8_t)b[i]);
	pad();
}

static void cpus(uint32_t n) {
	uint32_t i;
	char nm[32];
	begin("cpus");
	p32("#address-cells",1);
	p32("#size-cells",0);
	p32("timebase-frequency",TIMEBASE);
	for (i=0;i<n;i++) {
		snprintf(nm,sizeof nm,"cpu@%u",i);
		begin(nm);
		pstr("device_type","cpu");
		p32("reg",i);
		pstr("status","okay");
		pstr("compatible","riscv");
		pstr("riscv,isa","rv64imac");
		pstr("mmu-type","riscv,none");
		begin("interrupt-controller");
		p32("#interrupt-cells",1);
		pempty("interrupt-controller");
		pstr("compatible","riscv,cpu-intc");
		p32("phandle",i+1);
		end();
		end();
	}
	end();
}

static void clint(uint32_t n) {
	uint32_t i;
	begin("clint@2000000");
	pstr2("compatible","sifive,clint0","riscv,clint0");
	preg("reg",CLINT_BASE,CLINT_SIZE);
	phead("interrupts-extended",16*n);
	for (i=0;i<n;i++) {
		w32(i+1);
		w32(3);
		w32(i+1);
		w32(7);
	}
	end();
}

static void plic(uint32_t n) {
	uint32_t i;
	begin("plic@c000000");
	pstr2("compatible","sifive,plic-1.0.0","riscv,plic0");
	p32("#address-cells",0);
	p32("#interrupt-cells",1);
	pempty("interrupt-controller");
	preg("reg",PLIC_BASE,PLIC_SIZE);
	p32("riscv,ndev",PLIC_NDEV);
	phead("interrupts-extended",8*n);
	for (i=0;i<n;i++) {
		w32(i+1);
		w32(11);
	}
	p32("phandle",n+1);
	end();
}

static void serial(uint32_t n) {
	begin("serial@10000000");
	pstr("compatible","ns16550a");
	preg("reg",UART_BASE,UART_SIZE);
	p32("clock-frequency",UART_CLOCK);
	p32("reg-shift",0);
	p32("reg-io-width",1);
	p32("interrupt-parent",n+1);
	p32("interrupts",UART_IRQ);
	end();
}

int main(int argc,char **argv) {
	FILE *f;
	uint32_t n,i,total,offs,offt,offr,rsv;
	uint64_t ram,ird,irs;
	const char *out,*args;
	if (argc<6) {
		fprintf(stderr,"usage: %s <out.dtb> <nharts> <ram-size> <initrd-start> <initrd-size> [bootargs]\n",argv[0]);
		return 1;
	}
	out=argv[1];
	n=(uint32_t)strtoul(argv[2],NULL,0);
	ram=strtoull(argv[3],NULL,0);
	ird=strtoull(argv[4],NULL,0);
	irs=strtoull(argv[5],NULL,0);
	args=argc>6?argv[6]:"console=ttyS0 rdinit=/sbin/init";
	if (!n||n>4096)
		die("nharts out of range");
	if (!ram)
		die("ram size must be nonzero");
	begin("");
	p32("#address-cells",2);
	p32("#size-cells",2);
	pstr("compatible","typst,virt");
	pstr("model","typst");
	begin("chosen");
	pstr("bootargs",args);
	pstr("stdout-path","/soc/serial@10000000");
	if (irs) {
		p64("linux,initrd-start",ird);
		p64("linux,initrd-end",ird+irs);
	}
	end();
	begin("memory@80000000");
	pstr("device_type","memory");
	preg("reg",RAM_BASE,ram);
	end();
	cpus(n);
	begin("soc");
	p32("#address-cells",2);
	p32("#size-cells",2);
	pstr("compatible","simple-bus");
	pempty("ranges");
	clint(n);
	plic(n);
	serial(n);
	end();
	end();
	w32(FDT_END);
	rsv=16;
	offr=40;
	offs=offr+rsv;
	offt=offs+slen;
	total=offt+tlen;
	f=fopen(out,"wb");
	if (!f)
		die("cannot open output");
	{
		uint8_t h[40];
		uint32_t v[10];
		v[0]=FDT_MAGIC;
		v[1]=total;
		v[2]=offs;
		v[3]=offt;
		v[4]=offr;
		v[5]=FDT_VERSION;
		v[6]=FDT_COMPAT;
		v[7]=0;
		v[8]=tlen;
		v[9]=slen;
		for (i=0;i<10;i++) {
			h[i*4]=(uint8_t)(v[i]>>24);
			h[i*4+1]=(uint8_t)(v[i]>>16);
			h[i*4+2]=(uint8_t)(v[i]>>8);
			h[i*4+3]=(uint8_t)v[i];
		}
		if (fwrite(h,1,40,f)!=40)
			die("write failed");
	}
	{
		uint8_t z[16];
		memset(z,0,sizeof z);
		if (fwrite(z,1,16,f)!=16)
			die("write failed");
	}
	if (fwrite(sbuf,1,slen,f)!=slen)
		die("write failed");
	if (fwrite(tbuf,1,tlen,f)!=tlen)
		die("write failed");
	fclose(f);
	printf("%s: %u bytes, %u harts, ram %llu MiB\n",
		out,
		total,
		n,
		(unsigned long long)(ram>>20));
	return 0;
}
