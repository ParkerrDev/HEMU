U64 win_rate_pool,win_rate_clamp,win_rate_fmt,
      win_rate_old[4]={0x3F847AE147AE147C,0x3F71156F8C384072,
      0x3FA1156F8C384072,0x4058C00000000000}; //0.01,1001/240000,1001/30000,99
U8 win_rate_text[128];

Bool WinRateFind()
{//Find V5.03's constants, or the ones WinRateSet put there, in two functions.
  U64 a,start=GuestFun("WinMgrSleep"),pool=0,clamp=0,fmt=0;
  I64 i,limit;
  F64 d,q;
  Bool patched;
  if (!start || start+4120>=mem_size) return FALSE;
  for (a=start;a<start+4096;a++) {
    d=GuestU64(a)(F64);q=GuestU64(a+16)(F64);
    if (!MemCmp(mem+a,win_rate_old,24) || d==0.0000001 &&
	  GuestU64(a+8)(F64)==q/8 && (q==0.001 || q==1/60.0 || q==1/120.0)) {
      if (pool) return FALSE;
      pool=a;
    } else if ((d==99.0 || d==9999.0) && a>=start+2 &&
	  mem[a-2]==0x48 && 0xB8<=mem[a-1]<=0xBF) {
      if (clamp) return FALSE;
      clamp=a;
    }
  }
  start=GuestFun("WallPaper");
  if (!pool || !clamp || !start || start+4096>=mem_size) return FALSE;
  for (a=start;a<start+4096;a++)
    if (GuestU64(a)=='FPS:%2tf' || GuestU64(a)&0xFFFFFFFFFFFFFF=='FPS%3tf') {
      if (fmt) return FALSE;
      fmt=a;
    }
  patched=mem[fmt+3]=='%';
  if (!fmt || patched ^^ GuestU64(pool)!=win_rate_old[0] ||
	patched ^^ GuestU64(clamp)!=win_rate_old[3]) return FALSE;
  limit=MinI64(sizeof(win_rate_text)-1,mem_size-fmt);
  for (i=0;i<limit && mem[fmt+i];i++);
  if (i+patched>=limit) return FALSE;
  MemCpy(win_rate_text,"FPS:%2tf",8);
  MemCpy(win_rate_text+8,mem+fmt+8-patched,i-7+patched);
  win_rate_pool=pool;win_rate_clamp=clamp;win_rate_fmt=fmt;
  return TRUE;
}

Bool WinRateSet(I64 rate)
{//0 uses the timer's 1ms quantum. 30 restores the stock guest constants.
  F64 period;
  if (rate!=0 && rate!=30 && rate!=60 && rate!=120) return FALSE;
  if (!win_rate_pool && !WinRateFind) return FALSE;
  if (rate==30) {
    MemCpy(mem+win_rate_pool,win_rate_old,3*sizeof(U64));
    WrMem(win_rate_clamp,8,win_rate_old[3]);
    StrCpy(mem+win_rate_fmt,win_rate_text);
  } else {
    period=0.001;
    if (rate) period=1.0/rate;
    WrMem(win_rate_pool,8,0.0000001(U64));
    WrMem(win_rate_pool+8,8,(period/8)(U64));
    WrMem(win_rate_pool+16,8,period(U64));
    WrMem(win_rate_clamp,8,9999.0(U64));
    MemCpy(mem+win_rate_fmt,"FPS%3tf",7);
    StrCpy(mem+win_rate_fmt+7,win_rate_text+8);
  }
  //The old pacing grid belongs to the previous setting.
  WrMem(guest.winmgr_ideal_refresh_tS,8,
	GuestU64(guest.winmgr_last_refresh_tS));
  return TRUE;
}
