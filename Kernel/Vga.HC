U8 vga_dac[768];
I64 vga_read_pos,vga_write_pos;

U0 VgaPaletteSend(I64 i)
{//Scale six bits per gun to eight before handing the color to the host.
  U8 *c=vga_dac+i*3;
  I64 r=c[0]*255/63,g=c[1]*255/63,b=c[2]*255/63;
  __host_palette(i,r<<16|g<<8|b);
}

U0 VgaPaletteInit()
{//The EGA colors, with brown for dark yellow.
  I64 i,j;
  for (i=0;i<16;i++) {
    for (j=0;j<3;j++)
      vga_dac[i*3+j]=(i>>(2-j)&1)*42+i/8*21;
    if (i==6) vga_dac[19]=21;
    VgaPaletteSend(i);
  }
  vga_read_pos=vga_write_pos=0;
}

I64 VgaRead()
{//V5.03 reads only the DAC's data port.
  I64 v=vga_dac[vga_read_pos];
  vga_read_pos=(vga_read_pos+1)%768;
  return v;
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
