#define RENDER_CODE_NUM 9
#define RENDER_FRAME_SIZE 1024

class CRenderCode
{
  U64 addr,size;
  I64 next;
  U8 *bytes;
} render_code[RENDER_CODE_NUM];
Bool render_fast=TRUE,render_ready=FALSE;
U8 render_gate[65536];
I64 render_calls[RENDER_CODE_NUM];
U8 render_frame[RENDER_CODE_NUM]={24,40,40,40,56,56,0,0,40};
U64 video_reverse;
U64 render_dc_size,render_task_size,render_pages;

I64 RenderFastSet(I64 value=-1)
{
  if (value>=0) render_fast=value!=0;
  return render_fast;
}

Bool RenderRange(U64 addr,U64 size)
{
  return addr && addr<mem_size && GuestRange(addr,size);
}

Bool RenderOverlap(U64 a,U64 size_a,U64 b,U64 size_b)
{
  return a<b+size_b && b<a+size_a;
}

Bool RenderOverlap3(U64 a,I64 na,U64 b,I64 nb,U64 c,I64 nc)
{//Check each pair of buffers.
  return RenderOverlap(a,na,b,nb) || RenderOverlap(a,na,c,nc) ||
	RenderOverlap(b,nb,c,nc);
}

Bool RenderReadSafe(U64 addr,U64 size,I64 args=0)
{//Native prologues overwrite their frame before reading caller data.
  return RenderRange(addr,size) && !RenderOverlap(addr,size,
	reg[4]-RENDER_FRAME_SIZE,RENDER_FRAME_SIZE+args);
}

U64 RenderPages(U64 addr,U64 size)
{//64 KB pages folded into 64 bits; a clear bit is a sure miss.
  I64 p=addr>>16,n=(addr+size-1)>>16-p+1;
  if (!size || n>=64) return -1;
  n=1<<n-1;
  return n<<(p&63)|n>>(64-p&63);
}

Bool RenderHitsCode(U64 addr,U64 size)
{//Guest heaps and stacks usually lie outside the drawing code altogether.
  I64 i;
  if (!(RenderPages(addr,size)&render_pages)) return FALSE;
  for (i=0;i<RENDER_CODE_NUM;i++)
    if (render_code[i].addr && RenderOverlap(addr,size,
	  render_code[i].addr,render_code[i].size)) return TRUE;
  return FALSE;
}

Bool RenderWriteSafe(U64 addr,U64 size)
{
  return RenderReadSafe(addr,size,56) && !RenderHitsCode(addr,size);
}

U64 GuestCodeSize(U8 *name)
{//HashEntrySize uses the final address in CDbgInfo, not CHashFun.size.
  I64 off=GuestMember("CHashSrcSym","dbg_info"),m[3];
  U64 dbg=GuestU64(GuestHashFind(name,HTT_FUN)+off),first,last;
  if (off<0 || !dbg ||
	!GuestMembersGet("CDbgInfo","min_line\0max_line\0body\0",m,3))
    return 0;
  first=GuestU32(dbg+m[0]);last=GuestU32(dbg+m[1]);
  if (last<first || last-first>65536) return 0;
  last=GuestU32(dbg+m[2]+(last-first+1)*4);first=GuestU32(dbg+m[2]);
  if (first!=GuestFun(name) || last<=first || last-first>65536) return 0;
  return last-first;
}

U0 RenderCodeSave(I64 index,U8 *name,U8 *next=NULL)
{//Only the initial stock load establishes replacement eligibility.
  U64 addr=GuestFun(name),size;
  CRenderCode *code=&render_code[index];
  if (next) size=GuestFun(next)-addr;
  else size=GuestCodeSize(name);
  if (!size || size>65536 || !RenderRange(addr,size)) return;
  render_pages|=RenderPages(addr,size);
  code->addr=addr;code->size=size;code->bytes=MAlloc(size);
  MemCpy(code->bytes,mem+addr,size);
  if (render_frame[index]) {
    code->next=render_gate[addr&0xFFFF];
    render_gate[addr&0xFFFF]=index*2+1; //Bit zero is the JIT's entry flag.
  }
}

Bool RenderCodeOk(I64 index)
{
  CRenderCode *code=&render_code[index];
  return code->addr && !MemCmp(mem+code->addr,code->bytes,code->size);
}

U0 RenderInit()
{
  I64 size=GuestMember("CHashClass","size");
  if (render_ready) return;
  render_ready=TRUE; //Its tables start zeroed, once per machine.
  render_dc_size=GuestU64(GuestHashFind("CDC",HTT_CLASS)+size);
  render_task_size=GuestU64(GuestHashFind("CTask",HTT_CLASS)+size);
  if (!render_dc_size || !render_task_size) return;
  RenderCodeSave(0,"DCBlotColor8");
  RenderCodeSave(1,"DCBlotColor4","IsPixCovered0");
  RenderCodeSave(2,"GrUpdateLine64","GrUpdateLine64FlushCache");
  RenderCodeSave(3,"GrUpdateLine64FlushCache","DCBlotColor4");
  RenderCodeSave(4,"GrHLine");
  RenderCodeSave(5,"GrVLine");
  RenderCodeSave(6,"RandU16");
  RenderCodeSave(7,"IsPixCovered0","GrRopEquU8NoClipping");
  RenderCodeSave(8,"GrFillTri0");
  video_reverse=GuestVar("rev_bits_table");
}

U0 VideoLine(U64 vga_arg,U64 src_arg,I64 cnt,U64 dst_arg,Bool flush)
{//The line writer also maintains the OS's screen image and pointers.
  U64 vga=GuestU64(vga_arg),src=GuestU64(src_arg),dst=GuestU64(dst_arg),
	table=GuestU64(video_reverse),v,b,*s=mem+src,*d=mem+dst;
  I64 i,j;
  for (i=0;i<cnt;i++) {
    v=s[i];
    if (flush || v!=d[i]) {
      d[i]=v;
      for (b=j=0;j<64;j+=8)
	b|=mem[table+v>>j&255]<<j;
      WrMem(vga+i*8,8,b);
    }
  }
  WrMem(vga_arg,8,vga+cnt*8);
  WrMem(src_arg,8,src+cnt*8);
  WrMem(dst_arg,8,dst+cnt*8);
}

Bool VideoTry(I64 index)
{//Named graphics primitives; invalid ranges fall back to guest code.
  U64 *args=mem+reg[4],a=args[1],b=args[2],d=args[4],src,dst,v,carry=0;
  I64 cnt=args[3];
  if (index==1) {cnt=args[4];d=args[3];}
  if (rfl&F_DF || !(0<cnt<=RAM_SIZE/8)) return FALSE;
  if (index==1) {
    if (!RenderWriteSafe(a,cnt*4) || !RenderWriteSafe(d,cnt*8) ||
	  !RenderReadSafe(b,cnt*8) || RenderOverlap3(a,cnt*4,b,cnt*8,d,cnt*8))
      return FALSE;
    reg[0]=reg[2]=v=GuestU64(b+(cnt-1)*8);
    if (v!=GuestU64(d+(cnt-1)*8)) //The last changed quad's plane bits.
      reg[2]=((v>>3&0x0101010101010101)*0x0102040810204080)>>56;
    DCBlotColor4(mem+a,mem+b,mem+d,cnt);
    reg[3]=d+cnt*8;
    reg[8]=a+cnt*2;
    reg[9]=a+cnt*3;
  } else {
    src=GuestU64(b);dst=GuestU64(d);
    v=GuestU64(a)&0xFFFFFFFFFF;
    if (RenderOverlap3(v,cnt*8,src,cnt*8,dst,cnt*8) ||
	  RenderOverlap3(a,8,b,8,d,8) || !RenderWriteSafe(a,8) ||
	  !RenderWriteSafe(b,8) || !RenderWriteSafe(d,8) ||
	  !RenderWriteSafe(dst,cnt*8) || !RenderWriteSafe(v,cnt*8) ||
	  !RenderReadSafe(src,cnt*8) || !RenderReadSafe(video_reverse,8) ||
	  !RenderReadSafe(GuestU64(video_reverse),256))
      return FALSE;
    reg[3]=GuestU64(video_reverse); //Before the line can overwrite it.
    VideoLine(a,b,cnt,d,index==3);
    reg[0]=b;
    reg[8]=GuestU64(a);
    carry=reg[8]<8;
  }
  reg[1]=0;
  Arith(5,1,1,8);
  rfl=rfl&~1|carry;
  return TRUE;
}

I64 SpanFill(U64 dc,Bool vert,I64 a,I64 b,I64 c,I64 z1,I64 z2)
{//Guest pointers become surface buffers, laid out by this guest's classes.
  U8 *p=mem+dc;
  U64 win=*(p+of_dc.win_task)(U64 *),wz;
  I64 flags=*(p+of_dc.flags)(U32 *);
  CGrLineTask task;
  task.cover=NULL;task.win_z=0;task.rand=NULL;task.visible=NULL;
  task.seed=mem+msr_fsbase+of_task.rand_seed;
  task.flags=mem+msr_fsbase+of_task.task_flags;
  task.counter=&tsc;
  if (flags&DCF_SCRN_BITMAP && !(flags&DCF_ON_TOP) && win &&
	GuestU64(win+of_task.next_task)!=GuestU64(guest.sys_winmgr_task)) {
    wz=GuestU64(guest.gr_win_z_buf);
    if (wz && wz<mem_size) {
      task.cover=mem+wz;task.win_z=*(mem+win+of_task.win_z_num)(U16 *);
    }
  }
  return GrLineDraw(p,&of_dc,mem+win,&of_task,mem+*(p+of_dc.body)(U64 *),
	mem+*(p+of_dc.depth_buf)(U64 *),&task,flags,vert,a,b,c,z1,z2);
}

Bool RenderHitsDC(U64 a,I64 size,U64 dc,U64 body,U64 zbuf,I64 extent,
      Bool seed=TRUE)
{//Writes from one raster call may touch the DC, either bitmap or the seed.
  return RenderOverlap(a,size,dc,render_dc_size) ||
	RenderOverlap(a,size,body,extent) ||
	RenderOverlap(a,size,zbuf,extent*4) ||
	seed && RenderOverlap(a,size,msr_fsbase+of_task.rand_seed,8);
}

Bool RenderContextOk(U64 dc,U64 *points=NULL,CD3I32 *pt=NULL)
{//Validate the whole context before any span changes guest state.
  U64 body=GuestU64(dc+of_dc.body),zbuf=GuestU64(dc+of_dc.depth_buf),
	width=GuestU32(dc+of_dc.size[0]),height=GuestU32(dc+of_dc.size[1]),
	stride=GuestU32(dc+of_dc.width_internal),extent=stride*(height+1),win;
  I64 i,scroll_z=0;
  if (!RenderWriteSafe(dc,render_dc_size) || !(0<width<=4096) ||
	!(0<height<=4096) || !(width<=stride<=4096) ||
	!RenderRange(body,extent+1) || !RenderRange(zbuf,extent*4+1) ||
	!RenderReadSafe(msr_fsbase,render_task_size) ||
	GuestU64(msr_fsbase)!=msr_fsbase ||
	RenderHitsDC(msr_fsbase,render_task_size,dc,body,zbuf,extent,FALSE) ||
	!RenderWriteSafe(body,extent) || !RenderWriteSafe(zbuf,extent*4) ||
	!RenderWriteSafe(msr_fsbase+of_task.rand_seed,8) ||
	RenderOverlap3(body,extent,zbuf,extent*4,dc,render_dc_size) ||
	GuestU32(dc+of_dc.color)>>8&255>ROPB_MONO)
    return FALSE;
  if (GuestU32(dc+of_dc.flags)&DCF_SCRN_BITMAP) {
    win=GuestU64(dc+of_dc.win_task);
    if (!RenderReadSafe(win,render_task_size) || width>640 || height>480 ||
	  !RenderReadSafe(guest.gr_win_z_buf,8) ||
	  !RenderReadSafe(guest.sys_winmgr_task,8) ||
	  !RenderReadSafe(GuestU64(guest.gr_win_z_buf),80*60*2) ||
	  !(GuestU64(win+of_task.lo[0])<=GuestU64(win+of_task.hi[0])<width) ||
	  !(GuestU64(win+of_task.lo[1])<=GuestU64(win+of_task.hi[1])<height) ||
	  RenderHitsDC(win,render_task_size,dc,body,zbuf,extent,
	  win!=msr_fsbase) ||
	  RenderHitsDC(guest.gr_win_z_buf,8,dc,body,zbuf,extent) ||
	  RenderHitsDC(guest.sys_winmgr_task,8,dc,body,zbuf,extent))
      return FALSE;
    for (i=0;i<3;i++)
      if (!(-0x40000000<=*(mem+win+of_task.scroll[i])(I64 *)<=0x40000000))
	return FALSE;
    scroll_z=*(mem+win+of_task.scroll[2])(I64 *);
  }
  if (points)
    for (i=0;i<3;i++)
      if (RenderHitsDC(points[i],sizeof(CD3I32),dc,body,zbuf,extent) ||
	    !(-0x7FEFFFFF<=pt[i].z+scroll_z<=0x7FEFFFFF))
	return FALSE;
  return TRUE;
}

Bool RenderBlit8()
{
  U64 dst=GuestU64(reg[4]+8),src=GuestU64(reg[4]+16),
	sb=GuestU64(src+of_dc.body),db=GuestU64(dst+of_dc.body);
  CDC img,out;
  I64 width=GuestU32(src+of_dc.width_internal),
	height=GuestU32(src+of_dc.size[1]),n=width*height;
  if (!RenderReadSafe(src,render_dc_size) ||
	!RenderReadSafe(dst,render_dc_size) || !width || !height ||
	!RenderReadSafe(sb,n) || !RenderWriteSafe(db,n))
    return FALSE;
  img.width_internal=width;img.height=height;
  img.body=mem+sb;out.body=mem+db;
  DCBlotColor8(&out,&img);
  reg[0]=n;
  reg[1]=width;reg[2]=0;
  Arith(7,n,n,8);
  return TRUE;
}

Bool RenderTriangle()
{//Keep fan construction and transformation callbacks in GrFillPoly3.
  U64 dc=GuestU64(reg[4]+8),points[3],win;
  CD3I32 pt[3];
  I64 i,j,min=0,max,off;
  Bool vert;
  for (i=4;i<8;i++)
    if (!RenderCodeOk(i)) return FALSE;
  for (i=0;i<3;i++) {
    points[i]=GuestU64(reg[4]+16+i*8);
    if (!RenderReadSafe(points[i],sizeof(CD3I32))) return FALSE;
    MemCpy(&pt[i],mem+points[i],sizeof(CD3I32));
    if (!(-0x100000<=pt[i].x<=0x100000) ||
	  !(-0x100000<=pt[i].y<=0x100000) ||
	  !(-0x7FEFFFFF<=pt[i].z<=0x7FEFFFFF)) return FALSE;
    for (j=0;j<i;j++)
      if (!(-0x100000<=pt[i].z-pt[j].z<=0x100000)) return FALSE;
  }
  if (!RenderContextOk(dc,points,pt)) return FALSE;
  vert=GrTriVertical(pt,pt+1,pt+2); //GrFillTri0's clip, then its scan.
  max=GuestU32(dc+of_dc.size[!vert]);
  if (GuestU32(dc+of_dc.flags)&DCF_SCRN_BITMAP) {
    win=GuestU64(dc+of_dc.win_task);
    off=GuestU64(win+of_task.scroll[!vert])+GuestU64(win+of_task.lo[!vert]);
    min=-off;max=MinI64(max,GuestU64(win+of_task.hi[!vert]))-off;
  }
  reg[0]=GrTriScan(dc,&SpanFill,pt,pt+1,pt+2,vert,min,max);
  return TRUE;
}

Bool RenderSpan(Bool vert)
{//GrHLine(dc,x1,x2,y,z1,z2) or GrVLine(dc,x,y1,y2,z1,z2).
  I64 *args=mem+reg[4],i;
  if (!RenderCodeOk(6) || !RenderCodeOk(7)) return FALSE;
  for (i=2;i<=6;i++)
    if (!(-0x40000000<=args[i]<=0x40000000)) return FALSE;
  if (!RenderContextOk(args[1])) return FALSE;
  reg[0]=SpanFill(args[1],vert,args[2+vert],args[3+vert],args[4-vert*2],
	args[5],args[6]);
  return TRUE;
}

I64 RenderTry()
{//One entry check serves the interpreter and compiled dispatcher.
  I64 gate,i,res;
  if (!render_fast || !render_ready || reg[4]<RENDER_FRAME_SIZE ||
	!RenderRange(reg[4],56) ||
	RenderHitsCode(reg[4]-RENDER_FRAME_SIZE,RENDER_FRAME_SIZE)) return 0;
  for (gate=render_gate[rip&0xFFFF];gate;gate=render_code[i].next) {
    i=gate>>1;
    if (rip==render_code[i].addr && RenderCodeOk(i)) {
      if (!i) res=RenderBlit8;
      else if (i<4) res=VideoTry(i);
      else if (i==8) res=RenderTriangle;
      else res=RenderSpan(i==5);
      if (res) {
	render_calls[i]++;
	rip=GuestU64(reg[4]);reg[4]+=render_frame[i];
      }
      return res;
    }
  }
  return 0;
}
