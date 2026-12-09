I64 PolyTri(U64 dc,CD3I32 *pt)
{
  Bool vert=GrTriVertical(pt,pt+1,pt+2);
  I64 cross=!vert,min=0,max=RdMem(dc+of_dc.size[cross],4),off;
  U64 win;
  if (RdMem(dc+of_dc.flags,4)&DCF_SCRN_BITMAP) {
    win=RdMem(dc+of_dc.win_task,8);
    off=RdMem(win+of_task.scroll[cross],8)+RdMem(win+of_task.lo[cross],8);
    min=-off;max=MinI64(max,RdMem(win+of_task.hi[cross],8))-off;
  }
  return GrTriScan(dc,&SpanFill,pt,pt+1,pt+2,vert,min,max);
}
