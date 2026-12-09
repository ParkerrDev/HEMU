U8 ms_bytes[3],kbd_q[64];
U16 ps2q[16]; //Bit 8 marks a mouse reply.
I64 ms_left,ps2qh,ps2qt,ms_next,cfg_next;

U0 Ps2Resp(I64 b,I64 is_ms)
{//TempleOS polls command replies during keyboard and mouse installation.
  ps2q[ps2qt++&15]=b|is_ms<<8;
}

I64 kbd_qh,kbd_qt,kbd_cmd,kbd_type,kbd_prefix,kbd_pause,
      kbd_repeat_key,kbd_repeat_ns;
Bool kbd_repeat;

U0 KbdRst()
{//The stock snapshot's HomeLocalize selected KbdTypeMatic(0).
  ms_left=0;
  ps2qh=ps2qt=ms_next=cfg_next=0;
  kbd_qh=kbd_qt=0;
  kbd_cmd=kbd_type=kbd_prefix=kbd_pause=0;
  kbd_repeat_key=kbd_repeat_ns=0;
  kbd_repeat=FALSE;
}

U0 KeyPut(I64 sc)
{
  if (kbd_qt-kbd_qh<64) {
    kbd_q[kbd_qt++&63]=sc;
    KbdIrq(1);
  }
}

I64 KbdDeadline()
{//The high two rate bits select one through four quarter-seconds.
  I64 delay=kbd_type>>5;
  return KbdNow()+(delay+1)*250000000;
}

U0 KbdRptSet(Bool on)
{
  kbd_repeat=on;
  kbd_repeat_ns=KbdDeadline();
}

U0 InjectKey(I64 sc)
{//Raw set-1 bytes. Physical key timing affects IRQs, never the clock.
  I64 key;
  sc&=0xFF;
  KeyPut(sc);
  if (kbd_pause)
    kbd_pause--;
  else if (sc==0xE1) {
    kbd_pause=5;
    kbd_prefix=0;
  } else if (sc==0xE0)
    kbd_prefix=0x100;
  else {
    key=sc&0x7F|kbd_prefix;
    kbd_prefix=0;
    if (sc&0x80) {
      if (key==kbd_repeat_key) kbd_repeat_key=0;
    } else if (key!=0x1D && key!=0x2A && key!=0x36 && key!=0x38 &&
	  key!=0x11D && key!=0x138 && key!=0x12A && key!=0x136 &&
	  key!=0x15B && key!=0x15C && key!=0x15D && key!=0x137 &&
	  key!=0x3A && key!=0x45 && key!=0x46) {
      kbd_repeat_key=key;
      kbd_repeat_ns=KbdDeadline();
    }
  }
}

U0 KbdTick()
{//The last typematic key repeats at the guest's programmed PS/2 rate.
  I64 period;
  if (!kbd_repeat || !kbd_repeat_key)
    return;
  period=kbd_type&7;
  period+=8;
  period<<=kbd_type>>3&3;
  period=period*NS_SEC/240;
  while (KbdNow()>=kbd_repeat_ns && kbd_qt-kbd_qh<62) {
    if (kbd_repeat_key&0x100) KeyPut(0xE0);
    KeyPut(kbd_repeat_key&0x7F);
    kbd_repeat_ns+=period;
  }
}

I64 KbdGet()
{
  I64 b;
  if (ps2qh!=ps2qt)
    return ps2q[ps2qh++&15]&255;
  if (ms_left) {
    b=ms_bytes[3-ms_left];
    if (--ms_left) KbdIrq(12); //TempleOS reads one mouse byte per IRQ12.
    return b;
  }
  if (kbd_qh!=kbd_qt) {
    b=kbd_q[kbd_qh++&63];
    if (kbd_qh!=kbd_qt) KbdIrq(1);
    return b;
  }
  return 0;
}

I64 KbdStatus()
{
  I64 st=0x1C;
  if (ps2qh!=ps2qt) return st|1|ps2q[ps2qh&15]>>3&0x20;
  if (ms_left) return st|0x21;
  return st|(kbd_qh!=kbd_qt);
}

U0 KbdOut(I64 port,I64 v)
{
  if (port==0x64) {
    if (v==0xD4) ms_next=TRUE;
    else if (v==0x20) Ps2Resp(0x47,FALSE);
    else if (v==0x60) cfg_next=TRUE;
    else if (v==0xA9 || v==0xAB) Ps2Resp(0,FALSE);
    else if (v==0xAA) Ps2Resp(0x55,FALSE);
    return;
  }
  if (cfg_next) {
    cfg_next=FALSE;
    return;
  }
  if (ms_next) {
    ms_next=FALSE;
    Ps2Resp(0xFA,TRUE);
    if (v==0xFF) {
      Ps2Resp(0xAA,TRUE);
      Ps2Resp(0,TRUE);
    } else if (v==0xF2)
      Ps2Resp(0,TRUE);
    return;
  }
  Ps2Resp(0xFA,FALSE);
  if (kbd_cmd) {
    if (kbd_cmd==0xF3) {
      kbd_type=v&0x7F;
      kbd_repeat_ns=KbdDeadline();
    }
    kbd_cmd=0;
  } else if (v==0xF3 || v==0xED)
    kbd_cmd=v;
  else if (v==0xFF) {
    kbd_repeat_key=0;
    kbd_type=0x2B;
    Ps2Resp(0xAA,FALSE);
  }
}
