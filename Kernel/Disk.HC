#define CLUS_MASK	0x00FFFFFFFFFFFE00

U8 *dsk_tmp=NULL;
I64 dsk_info[3];

U8 *DskTmp(I64 size)
{//Zeroed scratch for one host call. DskRelease frees it.
  U8 *res=CAlloc(size+8);
  *res(U8 **)=dsk_tmp;dsk_tmp=res;
  return res+8;
}

U0 DskRelease(U8 *mark)
{
  U8 *next;
  while (dsk_tmp!=mark) {
    next=*dsk_tmp(U8 **);
    Free(dsk_tmp);dsk_tmp=next;
  }
}

I64 DskClusOff(U64 entry,I64 size,I64 bytes,I64 zero)
{//A table entry's cluster. zero lets v3's zero flag through.
  I64 off=entry&CLUS_MASK;
  if (entry&0x4000000000000000) DskFail("compressed cluster");
  if (entry&~(CLUS_MASK|1<<63|zero)) DskFail("reserved cluster bits");
  if (!off && entry>>63 || off && (off%size || off>bytes-size))
    DskFail("cluster bounds");
  return off;
}

I64 *DskInfo(I64 bytes)
{//Only image metadata crosses the host boundary. Disk bytes stay outside RAM.
  U32 hdr[26];
  U64 *q=hdr,*l1,*l2;
  I64 version,bits,size,entries,virtual_size,l1_cnt,l1_off,
	clusters,tables,i,j,off,n;
  dsk_info[0]=bytes;dsk_info[1]=dsk_info[2]=0;
  if (bytes<512 || bytes%512) DskFail("disk sector size");
  DskImageRead(0,sizeof(hdr),hdr);
  if (EndianU32(hdr[0])!=0x514649FB) return dsk_info;
  version=EndianU32(hdr[1]);bits=EndianU32(hdr[5]);
  virtual_size=EndianI64(q[3]);l1_cnt=EndianU32(hdr[9]);
  l1_off=EndianI64(q[5]);
  if (!(2<=version<=3)) DskFail("version");
  if (!(9<=bits<=21)) DskFail("cluster size");
  size=1<<bits;entries=size/8;
  if (EndianI64(q[1])) DskFail("backing files require a standalone image");
  if (EndianU32(hdr[8])) DskFail("encrypted disk");
  if (!(512<=virtual_size<=0x1FFFFFFFFFFFFF) || virtual_size%512)
    DskFail("disk sector size");
  if (version==3) {
    if (EndianI64(q[9])) DskFail("incompatible feature flags");
    n=EndianU32(hdr[25]);
    if (!(104<=n<=size) || n%8 || n>bytes) DskFail("header length");
  }
  clusters=(virtual_size+size-1)/size;
  tables=(clusters+entries-1)/entries;
  if (tables>l1_cnt || !(size<=l1_off<=bytes) ||
	l1_off%size || l1_cnt>(bytes-l1_off)/8)
    DskFail("L1 table bounds");
  l1=DskTmp(tables*8);l2=DskTmp(size);
  DskImageRead(l1_off,tables*8,l1);
  for (i=0;i<tables;i++)
    if (off=DskClusOff(EndianI64(l1[i]),size,bytes,0)) {
      n=MinI64(entries,clusters-i*entries);
      DskImageRead(off,n*8,l2);
      for (j=0;j<n;j++)
	DskClusOff(EndianI64(l2[j]),size,bytes,version==3);
    }
  dsk_info[0]=virtual_size;dsk_info[1]=bits;dsk_info[2]=l1_off;
  return dsk_info;
}

I64 DskOffset(I64 pos,I64 bits,I64 l1_off)
{//Where pos is in the image, -1 for a cluster that reads as zeros.
  I64 index=pos>>bits,entries=1<<(bits-3);
  U64 raw;
  DskImageRead(l1_off+index/entries*8,8,&raw);
  if (!(raw=EndianI64(raw)&CLUS_MASK)) return -1;
  DskImageRead(raw+index%entries*8,8,&raw);
  raw=EndianI64(raw);
  if (raw&1 || !(raw&=CLUS_MASK)) return -1;
  return raw+pos&(1<<bits-1);
}

class CWebFat
{
  I64 secs,fats,fat_size,root,fat_lba,data_lba,clus_bytes,clus_cnt,
	next_free,dir_clus,dir_last,dir_size;
  U32 *fat;
  U8 *dir;
};

I64 FatNext(CWebFat *fs,I64 clus)
{
  if (!(2<=clus<fs->clus_cnt)) DskFail("FAT32 chain bounds");
  return fs->fat[clus]&0xFFFFFFF;
}

I64 FatChainCnt(CWebFat *fs,I64 clus,I64 *_last=NULL)
{
  I64 cnt=0,last=clus;
  while (clus<0xFFFFFF8) {
    last=clus;clus=FatNext(fs,clus);
    if (++cnt>=fs->clus_cnt) DskFail("FAT32 cyclic chain");
  }
  if (_last) *_last=last;
  return cnt;
}

I64 FatChainIO(CWebFat *fs,I64 clus,I64 cnt,U8 *buf,Bool write=FALSE)
{//Adjacent clusters fit in one host sector transfer.
  I64 first,run,lba;
  while (cnt) {
    first=clus;run=0;
    do {
      clus=FatNext(fs,clus);run++;
    } while (run<cnt && clus==first+run);
    lba=fs->data_lba+(first-2)*fs->secs;
    if (write) DskSectorWrite(lba,run*fs->secs,buf);
    else DskSectorRead(lba,run*fs->secs,buf);
    cnt-=run;buf+=run*fs->clus_bytes;
  }
  return clus;
}

U8 fat_lfn_offs[13]={1,3,5,7,9,14,16,18,20,22,24,28,30};

I64 FatEntryClus(U8 *b)
{
  return *(b+20)(U16 *)<<16|*(b+26)(U16 *);
}

I64 FatScan(CWebFat *fs,U16 *filename=NULL,I64 dir_bit=0)
{//Each short entry ends one name. An unnamed scan lists the directory.
  U16 name[261];
  I64 i,n,seq,ch,pos;
  U8 *b=fs->dir;
  MemSet(name,0,sizeof(name));
  for (pos=0;pos<fs->dir_size && *b;pos+=32,b+=32) {
    if (*b==0xE5) MemSet(name,0,sizeof(name));
    else if (b[11]==0xF) {
      seq=*b&31;
      if (!(1<=seq<=20)) DskFail("FAT32 long name");
      if (*b&0x40) MemSet(name,0,sizeof(name));
      for (i=0;i<13;i++) {
	ch=*(b+fat_lfn_offs[i])(U16 *);
	if (ch==0xFFFF) ch=0;
	name[(seq-1)*13+i]=ch;
      }
    } else {
      if (!name[0])
	for (i=0,n=0;i<11;i++) {
	  if (i==8) {
	    if (b[i]==32) break;
	    name[n++]='.';
	  }
	  if (b[i]!=32) name[n++]=b[i];
	}
      if (filename) {
	if (b[11]&0x10==dir_bit && DskNameEq(name,filename)) return pos;
      } else if (name[0] && *b!='.') //Not . or ..
	DskEntry(name,b[11],FatEntryClus(b),*(b+28)(U32 *),pos);
      MemSet(name,0,sizeof(name));
    }
  }
  return -1;
}

CWebFat *FatFindDir(I64 disk_size,U16 *path)
{//Opens the first FAT32 partition and reads the directory at path.
  U8 buf[512],*mark;
  U16 part[261];
  I64 i,off=0,total;
  CWebFat *fs=DskTmp(sizeof(CWebFat));
  DskSectorRead(0,1,buf);
  if (*(buf+510)(U16 *)==0xAA55)
    for (i=450;i<514 && !off;i+=16)
      if (buf[i]==0xB || buf[i]==0xC) off=*(buf+i+4)(U32 *);
  if (off>=disk_size/512) DskFail("FAT32 partition bounds");
  DskSectorRead(off,1,buf);
  fs->secs=buf[13];fs->fats=buf[16];
  fs->fat_size=*(buf+36)(U32 *);fs->root=*(buf+44)(U32 *);
  fs->fat_lba=off+*(buf+14)(U16 *);
  fs->data_lba=fs->fat_lba+fs->fats*fs->fat_size;
  total=*(buf+32)(U32 *);
  if (*(buf+11)(U16 *)!=512 || !fs->secs || fs->secs&(fs->secs-1) ||
	fs->secs>128 || !(1<=fs->fats<=2) || !fs->fat_size ||
	fs->fat_lba<=off || fs->data_lba>=off+total || off+total>disk_size/512)
    DskFail("FAT32 dimensions");
  fs->clus_bytes=fs->secs*512;fs->next_free=2;
  fs->clus_cnt=(off+total-fs->data_lba)/fs->secs+2;
  if (fs->clus_cnt>fs->fat_size*128 || !(2<=fs->root<fs->clus_cnt))
    DskFail("FAT32 cluster bounds");
  fs->fat=DskTmp(fs->fat_size*512);
  DskSectorRead(fs->fat_lba,fs->fat_size,fs->fat);
  mark=dsk_tmp;fs->dir_clus=fs->root;
  while (TRUE) {
    i=FatChainCnt(fs,fs->dir_clus,&fs->dir_last);
    fs->dir_size=i*fs->clus_bytes;fs->dir=DskTmp(fs->dir_size);
    FatChainIO(fs,fs->dir_clus,i,fs->dir);
    while (*path=='/') path++;
    if (!*path) return fs;
    for (i=0;*path && *path!='/';i++) {
      if (i==260) DskFail("FAT32 path length");
      part[i]=*path++;
    }
    part[i]=0;
    if ((i=FatScan(fs,part,0x10))<0) DskFail("directory not found");
    fs->dir_clus=FatEntryClus(fs->dir+i);
    DskRelease(mark);
  }
}

I64 FatRead(I64 disk_size,U16 *path,U16 *filename)
{//A NULL filename lists the directory.
  CWebFat *fs=FatFindDir(disk_size,path);
  I64 pos=FatScan(fs,filename),clus,cnt,size;
  U8 *buf;
  if (pos<0) return -1;
  clus=FatEntryClus(fs->dir+pos);size=*(fs->dir+pos+28)(U32 *);
  cnt=(size+fs->clus_bytes-1)/fs->clus_bytes;
  if (cnt && cnt>FatChainCnt(fs,clus)) DskFail("FAT32 file size");
  buf=DskTmp(cnt*fs->clus_bytes);FatChainIO(fs,clus,cnt,buf);
  DskResult(buf,size);
  return size;
}

I64 FatChainAdd(CWebFat *fs,I64 cnt,I64 last=0)
{//Allocate first-fit clusters in one pass, linking from last if supplied.
  I64 clus,first=0;
  for (clus=fs->next_free;clus<fs->clus_cnt;clus++)
    if (!(fs->fat[clus]&0xFFFFFFF)) {
      if (!first) first=clus;
      if (last) fs->fat[last]=clus;
      fs->fat[clus]=0xFFFFFFF;last=clus;
      if (!--cnt) {
	fs->next_free=clus+1;
	return first;
      }
    }
  DskFail("disk full");
  return 0;
}

U8 FatShortCh(I64 ch)
{
  if ('a'<=ch<='z') ch-=32;
  if ('A'<=ch<='Z' || '0'<=ch<='9' || ch=='_') return ch;
  return '_';
}

I64 *FatWrite(I64 disk_size,U16 *path,U16 *filename,U8 *src,I64 size)
{//Every name gets long entries, so its short alias need only be valid.
  CWebFat *fs=FatFindDir(disk_size,path);
  I64 pos=FatScan(fs,filename),clus,first,i,j,n=0,dot=0,lfn,sum=0,
	at,need,cnt,seq;
  U8 short_name[11],*b;
  while (filename[n]) {
    if (filename[n]=='.') dot=n;
    if (++n>255) DskFail("FAT32 filename length");
  }
  if (!n) DskFail("FAT32 empty filename");
  if (!dot) dot=n;
  MemSet(short_name,32,11);
  for (i=0;i<8 && i<dot;i++)
    short_name[i]=FatShortCh(filename[i]);
  for (i=0;i<3 && dot+1+i<n;i++)
    short_name[8+i]=FatShortCh(filename[dot+1+i]);
  lfn=(n+12)/13;
  if (pos>=0) {
    clus=FatEntryClus(fs->dir+pos);
    if (*(fs->dir+pos+28)(U32 *)) FatChainCnt(fs,clus);
    while (2<=clus<0xFFFFFF8) {
      i=FatNext(fs,clus);fs->fat[clus]=0;clus=i;
    }
    fs->dir[pos]=0xE5;
    for (i=pos-32;i>=0 && fs->dir[i+11]==0xF;i-=32)
      fs->dir[i]=0xE5;
  }
  need=MaxI64(1,(size+fs->clus_bytes-1)/fs->clus_bytes);
  first=FatChainAdd(fs,need);
  for (i=at=0;i<fs->dir_size && i-at<=lfn*32;i+=32)
    if (fs->dir[i] && fs->dir[i]!=0xE5) at=i+32;
  if (at+lfn*32>=fs->dir_size) {
    cnt=(at+lfn*32+32-fs->dir_size+fs->clus_bytes-1)/fs->clus_bytes;
    FatChainAdd(fs,cnt,fs->dir_last);
    b=DskTmp(fs->dir_size+cnt*fs->clus_bytes);
    MemCpy(b,fs->dir,fs->dir_size);
    fs->dir=b;fs->dir_size+=cnt*fs->clus_bytes;
  }
  for (i=0;i<11;i++) sum=(sum>>1|(sum&1)<<7+short_name[i])&0xFF;
  for (i=0;i<lfn;i++) {
    b=fs->dir+at+i*32;MemSet(b,0,32);seq=lfn-i;
    b[0]=seq|!i<<6;b[11]=0xF;b[13]=sum;
    for (j=0;j<13;j++) {
      pos=(seq-1)*13+j;
      if (pos<=n) *(b+fat_lfn_offs[j])(U16 *)=filename[pos];
      else *(b+fat_lfn_offs[j])(U16 *)=0xFFFF;
    }
  }
  b=fs->dir+at+lfn*32;MemSet(b,0,32);
  MemCpy(b,short_name,11);b[11]=0x20;
  *(b+24)(U16 *)=46<<9|6<<5|11;
  *(b+20)(U16 *)=first>>16;*(b+26)(U16 *)=first;
  *(b+28)(U32 *)=size;
  clus=FatChainIO(fs,first,size/fs->clus_bytes,src,TRUE);
  if (cnt=size%fs->clus_bytes) {
    b=DskTmp(fs->clus_bytes);MemCpy(b,src+size-cnt,cnt);
    FatChainIO(fs,clus,1,b,TRUE);
  }
  FatChainIO(fs,fs->dir_clus,fs->dir_size/fs->clus_bytes,fs->dir,TRUE);
  for (i=0;i<fs->fats;i++)
    DskSectorWrite(fs->fat_lba+i*fs->fat_size,fs->fat_size,fs->fat);
  dsk_info[0]=first;dsk_info[1]=need;
  return dsk_info;
}
