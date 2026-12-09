U64 video_image;
#include "VideoPlanes"

U0 CaptureBuf(U64 src,Bool planar)
{//Publish a complete 640x480 screen from either guest buffer format.
  I64 bytes=640*480;
  if (planar) bytes/=2;
  if (!src || !GuestRange(src,bytes) || g_win_surface || !__capture_lock) return;
  if (planar) VideoPlanes(mem+src,g_desk,FALSE);
  else MemCpy(g_desk,mem+src,bytes);
  g_desk_ready=1;
  g_desk_seq++;
  __capture_unlock;
}

U0 CaptureFrom(U64 src)
{
  CaptureBuf(src,FALSE);
}

U0 VideoCapture()
{//The completed planar screen image includes TempleOS's native zoom.
  U64 dc=GuestU64(video_image);
  if (dc && dc<mem_size && GuestU32(dc+of_dc.width_internal)==640 &&
	GuestU32(dc+of_dc.size[1])==480)
    CaptureBuf(GuestU64(dc+of_dc.body),TRUE);
}
