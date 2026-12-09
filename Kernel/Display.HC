U64 win_rate_pool,win_rate_clamp,win_rate_fmt,win_rate_old[4];
U8 win_rate_text[128];

Bool WinRateFind()
{//Validate V5.03's constants inside the two named guest functions.
  U64 a,start=GuestFun("WinMgrSleep"),pool=0,clamp=0,fmt=0,word;
  I64 i,limit;
  F64 d,p,q;
  Bool patched;
  if (!start || start+4096>=mem_size) return FALSE;
  for (a=start;a<start+4096;a++) {
    d=GuestU64(a)(F64);
    if (Abs(d-0.01)<1e-15 || d==0.0000001) {
      p=GuestU64(a+8)(F64);q=GuestU64(a+16)(F64);
      if (d==0.0000001 && p==q/8 && (q==0.001 || q==1/60.0 || q==1/120.0) ||
	    d!=0.0000001 && Abs(p-1001/240000.0)<1e-15 && Abs(q-1001/30000.0)<1e-15) {
	if (pool) return FALSE;
	pool=a;
      }
    } else if ((d==99.0 || d==9999.0) && a>=start+2 &&
	  mem[a-2]==0x48 && 0xB8<=mem[a-1]<=0xBF) {
      if (clamp) return FALSE;
      clamp=a;
    }
  }
  if (!pool || !clamp) return FALSE;
  start=GuestFun("WallPaper");
  if (!start || start+4096>=mem_size) return FALSE;
  for (a=start;a<start+4096;a++)
    if (mem[a]=='F') {
      word=GuestU64(a);
      if (word=='FPS:%2tf' || word&0x00FFFFFFFFFFFFFF=='FPS%3tf') {
	if (fmt) return FALSE;
	fmt=a;
      }
    }
  if (!fmt) return FALSE;
  patched=mem[fmt+3]=='%';
  if (patched!=(GuestU64(pool)(F64)==0.0000001) ||
	patched!=(GuestU64(clamp)(F64)==9999.0)) return FALSE;
  limit=MinI64(sizeof(win_rate_text)-1,mem_size-fmt);
  for (i=0;i<limit && mem[fmt+i];i++);
  if (i+patched>=limit) return FALSE;
  if (patched) {
    MemCpy(win_rate_text,"FPS:%2tf",8);
    MemCpy(win_rate_text+8,mem+fmt+7,i-6);
    //Restore V5.03's constants with their native decimal rounding.
    win_rate_old[0]=0x3F847AE147AE147C;
    win_rate_old[1]=0x3F71156F8C384072;
    win_rate_old[2]=0x3FA1156F8C384072;
    win_rate_old[3]=0x4058C00000000000;
  } else {
    MemCpy(win_rate_text,mem+fmt,i+1);
    MemCpy(win_rate_old,mem+pool,3*sizeof(U64));
    win_rate_old[3]=GuestU64(clamp);
  }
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
