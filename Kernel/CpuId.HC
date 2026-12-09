U0 CpuId()
{//The long-mode model is independent of the host's instruction set.
  U64 leaf=reg[0]&0xFFFFFFFF;
  reg[0]=reg[1]=reg[2]=reg[3]=0;
  if (!leaf) {
    reg[0]=1;
    reg[3]=0x756E6547;reg[2]=0x49656E69;reg[1]=0x6C65746E;
  } else if (leaf==1) {
    reg[0]=0x6FB;
    reg[3]=(MyCore&0xFF)<<24|(g_ncore&0xFF)<<16|8<<8;
    reg[2]=0x01008331; //FPU TSC MSR CX8 APIC CMOV FXSR
    if (g_ncore>1) reg[2]|=1<<28; //HTT
  } else if (leaf==0x80000000)
    reg[0]=0x80000001;
  else if (leaf==0x80000001)
    reg[2]=1<<29; //LM
}
