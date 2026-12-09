#include "Cpu"
#include "SnapRegs"
#include "Display"

Bool g_names_ok;
U64 g_inited,g_clock_line;

U0 Present()
{//Startup never exposes an incomplete draw buffer.
  if (g_clock_line) {
    if (!g_desk_ready || !mem[g_clock_line]) return;
    g_clock_line=0;
    g_present_seq=g_desk_seq; //The completed buffer can precede WallPaper.
  }
  if (g_desk_ready && g_desk_seq!=g_present_seq) {
    __present(g_desk,640,480);
    g_present_seq=g_desk_seq;
  }
}

U0 Frame()
{
  I64 sc,mb=__host_msb,budget=MaxI64(__host_budget,1);
  if (g_names_ok) {
    GuestMouseXY(__host_msx,__host_msy);
    GuestMouseAxis(of_d3.z,__host_wheel,FALSE);
    mem[guest.ms_lb]=mb&1;mem[guest.ms_rb]=mb>>1&1;
    mem[guest.ms_hard_installed]=1;
  }
  //IRQ1 owns the consumer. Excess events stay queued in the host.
  while (kbd_qt-kbd_qh<64 && (sc=__host_key)>=0)
    InjectKey(sc);
  TimeFrame(ClampI64(__host_ns,0,100000000),budget);
  Run(icount+budget);
  Present;
}

U64 CaptureAt(U64 update,U8 *callee)
{//Where update goes on after its first direct call to callee, else 0. Step
//captures the frame there, before it executes that instruction.
  U64 a,fun=GuestFun(callee);
  if (update && fun)
    for (a=update;a<update+1024 && a<=mem_size-5;a++)
      if (mem[a]==0xE8 && (a+5+*(mem+a+1)(I32 *))&0xFFFFFFFF==fun) {
	g_capture_gate[(a+5)&0xFFFF]=1;
	return a+5;
      }
  return 0;
}

U0 HemuInit()
{
  F64 resume_tS;
  I64 wall_line;
  U64 wall,update;
  InitMem(RAM_SIZE+SCR_SIZE);
  __snap_load(mem);
  g_gc_sentinel=RAM_SIZE+SCR_SIZE-16;
  mem[g_gc_sentinel]=0xF4;
  DevRst;
  SetSnapRegs;
  if (g_names_ok=GuestNamesFind(g_cpu_st[0].f_msr_fsbase) &&
	GuestMembersGet("CDC","width\0height\0width_internal\0color\0"
	"bkcolor\0dither_probability_u16\0cur_x\0cur_y\0collision_cnt\0"
	"nearest_dist\0min_x\0min_y\0max_x\0max_y\0flags\0win_task\0body\0"
	"depth_buf\0",of_dc.size) &&
	GuestMembersGet("CTask","pix_left\0pix_top\0pix_right\0pix_bottom\0"
	"scroll_x\0scroll_y\0scroll_z\0task_flags\0next_task\0win_z_num\0"
	"rand_seed\0",of_task.lo)) {
    hpet_freq=GuestU64(guest.hpet_freq);
    //RAM-only captures lack device clocks. Resume the epoch tS deadlines use.
    resume_tS=*(mem+guest.winmgr_last_refresh_tS)(F64 *);
    tsc=ToI64(resume_tS*NS_SEC);
    hpet_ctr=GuestU64(guest.hpet_initial)+ToI64(resume_tS*hpet_freq);
    wall=GuestU64(GuestVar("wall"));
    wall_line=GuestMember("CWallPaperGlbls","top_line");
    if (wall && wall_line>=0 && wall+wall_line<RAM_SIZE) {
      g_clock_line=wall+wall_line;
      mem[g_clock_line]=0; //Wait for a fresh WallPaper clock before display.
    }
    update=GuestFun("GrUpdateScrn"); //Capture after its VGA and text updates.
    g_capture_rip=CaptureAt(update,"GrUpdateVGAGraphics");
    g_capture_text=CaptureAt(update,"GrUpdateTextModeText");
    video_image=guest.gr_image;
    RenderInit;
  } else
    HemuLog("HEMU: this guest lacks a name HEMU needs; emulating only.\n");
  g_jit_on=CoreAttach;
  g_inited=1;
}

U0 GuestCacheDrop()
{//Disk replacement can arrive while the guest is paused. A null drive
//makes the next disk lookup miss without disturbing the guest's LRU links.
  I64 of[2],slot,count=0;
  U64 root,p;
  if (!GuestMembersGet("CCacheBlk","next_lru\0dv\0",of) ||
	!GuestMembersGet("CBlkDevGlbls","cache_ctrl\0",&slot,"blkdev"))
    return;
  root=p=GuestU64(slot);
  if (!RenderRange(root,of[0]+8)) return;
  while ((p=GuestU64(p+of[0]))!=root && count++<0x100000) {
    if (!RenderRange(p,MaxI64(of[0],of[1])+8)) break;
    *(mem+p+of[1])(U64 *)=0;
  }
}

U64 CoreRelease()
{//Discard boot IPIs before the waiting application cores start.
  MemSet(g_ipi_pending+1,0,(g_ncore-1)*sizeof(U64));
  return g_ipi_pending;
}

U0 SnapshotResume()
{//A full machine image already has its CPU and devices.
  I64 i;
  MemSet(g_jit_slots,0,sizeof(g_jit_slots));
  g_jit_on=CoreAttach;
  for (i=0;i<16;i++)
    VgaPaletteSend(i);
  UpdateSpk;
  g_present_seq=g_desk_seq-1;
  Present;
}

U0 Main()
{
  if (!g_inited)
    HemuInit;
  Frame;
}

Main;
