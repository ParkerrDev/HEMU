U8 vga_dac[768];
I64 vga_read_pos,vga_write_pos;

U0 VgaPaletteSend(I64 i)
{//Scale six bits per gun to eight before handing the color to the host.
  U8 *c=vga_dac+i*3;
  I64 r=c[0]*255/63,g=c[1]*255/63,b=c[2]*255/63;
  __host_palette(i,r<<16|g<<8|b);
}

U0 VgaPaletteInit()
{
  I64 i,j,bright,gun;
  for (i=0;i<16;i++) {
    bright=i>>3;
    for (j=0;j<3;j++) {
      gun=i>>(2-j)&1;
      vga_dac[i*3+j]=gun*42+bright*21;
    }
    if (i==6) vga_dac[i*3+1]=21;
    VgaPaletteSend(i);
  }
  vga_read_pos=vga_write_pos=0;
}

I64 VgaRead(I64 port)
{
  I64 v;
  switch (port) {
    case 0x3C6: return 255;
    case 0x3C8: return vga_write_pos/3;
    case 0x3C9:
      v=vga_dac[vga_read_pos];
      vga_read_pos=(vga_read_pos+1)%768;
      return v;
  }
  return 0;
}

U0 VgaWrite(I64 port,I64 v)
{
  switch (port) {
    case 0x3C7: vga_read_pos=(v&255)*3; break;
    case 0x3C8: vga_write_pos=(v&255)*3; break;
    case 0x3C9:
      vga_dac[vga_write_pos]=v&63;
      vga_write_pos=(vga_write_pos+1)%768;
      if (vga_write_pos && vga_write_pos<=48 && !(vga_write_pos%3))
        VgaPaletteSend(vga_write_pos/3-1);
  }
}
