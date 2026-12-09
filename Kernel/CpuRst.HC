U0 Reset()
{//A fresh CPU for each check.
  I64 i;
  DevRst;
  for (i=0;i<16;i++) {
    reg[i]=0;xmm_lo[i]=0;xmm_hi[i]=0;
  }
  rip=rfl=halted=icount=g_badop=tsc=0;
  cr0=cr2=cr3=cr4=cr8=0;
  idtr_base=idtr_limit=gdtr_base=gdtr_limit=0;
  reg[4]=0x100000;g_cs=8;g_ss=0x10;
}
