U0 SnapCoreSet(I64 core,U64 *regs,U64 pc,U64 flags,U64 fsb,U64 gsb,
      U64 cw,U64 sw,I64 top)
{//The capture contains a halted CPU with an empty x87 stack.
  CCpuState *cpu=&g_cpu_st[core];
  MemCpy(cpu->f_reg,regs,16*sizeof(U64));
  cpu->f_rip=pc;cpu->f_rfl=flags;cpu->f_halted=1;
  cpu->f_msr_fsbase=fsb;cpu->f_msr_gsbase=gsb;
  cpu->f_x87_cw=cw;cpu->f_x87_sw=sw;cpu->f_fsp=top;
  MemSet(cpu->f_fpr,0,8*sizeof(F64));
  MemSet(cpu->f_xmm,0,32*sizeof(U64));
}

U0 SnapDevSet()
{//Interrupt controllers and PIT state in both stock captures.
  pic[0].base=0x20;pic[1].base=0x28;
  pic[0].mask=0xF8;pic[1].mask=0xEF;
  pic[0].irr=pic[1].irr=pic[0].isr=pic[1].isr=0;
  pit[0].reload=pit[0].divisor=pit_counter=1192;
  tsc=irq_count=hpet_ctr=rtc_idx=icount=g_badop=0;
}
