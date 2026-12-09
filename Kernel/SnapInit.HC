U0 SnapCoreSet(I64 core,U64 *regs,U64 fsb,U64 gsb,U64 sw)
{//The capture contains a CPU halted in the idle loop with an empty x87 stack.
  CCpuState *cpu=&g_cpu_st[core];
  MemCpy(cpu->f_reg,regs,16*sizeof(U64));
  cpu->f_rip=0xCC3A;cpu->f_rfl=0x246;cpu->f_halted=1;
  cpu->f_msr_fsbase=fsb;cpu->f_msr_gsbase=gsb;
  cpu->f_x87_cw=0x37F;cpu->f_x87_sw=sw;cpu->f_fsp=0;
  MemSet(cpu->f_fpr,0,8*sizeof(F64));
  MemSet(cpu->f_xmm,0,32*sizeof(U64));
}

U0 SnapDevSet(I64 ncore)
{//Shared CPU tables, interrupt controllers and PIT state in both captures.
  g_ncore=ncore;
  cr0=0x80000031;cr3=0x10B000;cr4=0xB0;msr_efer=0x500;
  gdtr_base=0x8020;gdtr_limit=0x107F;
  idtr_base=0x15E82C28;idtr_limit=0xFFF;
  g_cs=0x40;g_ss=0x60;
  pic[0].base=0x20;pic[1].base=0x28;
  pic[0].mask=0xF8;pic[1].mask=0xEF;
  pic[0].irr=pic[1].irr=pic[0].isr=pic[1].isr=0;
  pit[0].reload=pit[0].divisor=pit_counter=1192;
  tsc=irq_count=hpet_ctr=rtc_idx=icount=g_badop=0;
}
