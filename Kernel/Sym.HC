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

class CGuestDC:CGrLineDC
{
  I64 flags,win_task,body,depth_buf;
} of_dc;
class CGuestTask:CGrLineWin
{
  I64 task_flags,next_task,win_z_num,rand_seed;
} of_task;
