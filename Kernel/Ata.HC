I64 ata_left,ata_pos,ata_wlba,ata_wcnt;
Bool ata_wr;
U8 *ata_data;
U16 ata_regs[4]; //Sector count, then the three LBA registers.

I64 AtaLba()
{//The guest writes the high byte of each LBA register first.
  U64 lba=0;
  I64 i;
  for (i=3;i>0;i--)
    lba=lba<<8|ata_regs[i]>>8;
  for (i=3;i>0;i--)
    lba=lba<<8|ata_regs[i]&255;
  return lba;
}

U64 AtaData(I64 size,U64 value=0,Bool write=FALSE)
{//A PIO access consumes at most the bytes left in this command.
  U8 *p;
  if (write!=ata_wr || !ata_left) return 0;
  if (size>ata_left) size=ata_left;
  p=ata_data+ata_pos;
  ata_pos+=size;ata_left-=size;
  if (write) {
    MemCpy(p,&value,size);
    if (!ata_left) __host_disk_wr(ata_wlba,ata_wcnt,ata_data);
  } else MemCpy(&value,p,size);
  return value;
}

U0 AtaWrite(I64 reg_num,U64 value,I64 size)
{//V5.03 transfers with READ MULTIPLE and WRITE MULTIPLE, 28 or 48 bit.
  if (!reg_num) AtaData(size,value,TRUE);
  else if (reg_num>=2 && reg_num<=5)
    ata_regs[reg_num-2]=ata_regs[reg_num-2]<<8|value&255;
  else if (reg_num==7) {
    ata_wr=value==0x39 || value==0xC5;
    ata_left=ata_pos=0;
    if (ata_wr || value==0x29 || value==0xC4) {
      ata_wcnt=ata_regs[0];
      if (!ata_wcnt || ata_wcnt>256) ata_wcnt=256;
      ata_wlba=AtaLba();
      ata_data=AtaBuffer(ata_wlba,ata_wcnt,ata_wr);
      if (ata_data) ata_left=ata_wcnt*512;
    }
    MemSet(ata_regs,0,sizeof(ata_regs));
  }
}
