U64 IsaIn(I64 port,I64 size)
{//Ports answered by the same devices on the interpreter and KVM.
  switch (port) {
    case 0x60: return KbdGet();
    case 0x64: return KbdStatus();
    case 0x71: return RtcRead(rtc_idx);
    case 0x1F0: return AtaData(size);
    case 0x1F7: return 0x40|(ata_left!=0)<<3;
    case 0x3C6: case 0x3C8: case 0x3C9: return VgaRead(port);
  }
  return 0;
}

U0 IsaOut(I64 port,U64 v,I64 size)
{
  if (port>=0x1F0 && port<=0x1F7)
    AtaWrite(port&7,v,size);
  else if (port==0x60 || port==0x64)
    KbdOut(port,v&255);
  else if (port==0x70)
    rtc_idx=v&0x7F;
  else
    VgaWrite(port,v);
}
