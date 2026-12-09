U64 GuestU64(U64 a)
{//Guest words can start at any byte. Outside RAM they read 0.
  if (a<=mem_size-8) return *(mem+a)(U64 *);
  return 0;
}

U64 GuestU32(U64 a)
{
  if (a<=mem_size-4) return *(mem+a)(U32 *);
  return 0;
}

#define GUEST_CHAR U8
#include "GuestFind"

U64 GuestCallRet(U64 fun,U64 callee,I64 len)
{//Where fun goes on after its first direct call to callee, 0 if within len
//bytes it makes none.
  U64 a;
  if (!fun || !callee || len<=0 || !GuestRange(fun,5)) return 0;
  len=MinI64(len,mem_size-fun-4);
  for (a=fun;a<fun+len;a++)
    if (mem[a]==0xE8 &&
	  (a+5+*(mem+a+1)(I32*))&0xFFFFFFFF==callee)
      return a+5;
  return 0;
}

class CGuestDC:CGrLineDC
{
  I64 flags,win_task,body,depth_buf;
} of_dc;
class CGuestTask:CGrLineWin
{
  I64 task_flags,next_task,win_z_num,rand_seed;
} of_task;

Bool GuestRasterFind()
{
  return GuestMembersGet("CDC","width\0height\0width_internal\0color\0"
	"bkcolor\0dither_probability_u16\0cur_x\0cur_y\0collision_cnt\0"
	"nearest_dist\0min_x\0min_y\0max_x\0max_y\0flags\0win_task\0body\0"
	"depth_buf\0",of_dc.size) &&
	GuestMembersGet("CTask","pix_left\0pix_top\0pix_right\0pix_bottom\0"
	"scroll_x\0scroll_y\0scroll_z\0task_flags\0next_task\0win_z_num\0"
	"rand_seed\0",of_task.lo);
}
