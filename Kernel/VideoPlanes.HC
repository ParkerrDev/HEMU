U64 video_spread[256];
Bool video_ready=FALSE;

Bool VideoPlanes(U8 *src,U64 *dst,Bool check)
{//The leftmost pixel is the low bit of each of the four 38,400-byte planes.
  I64 i;
  U64 pixels;
  Bool changed=FALSE;
  if (!video_ready) {
    video_spread[0]=0;
    for (i=1;i<256;i++)
      video_spread[i]=video_spread[i>>1]<<8|i&1;
    video_ready=TRUE;
  }
  for (i=0;i<38400;i++) {
    pixels=video_spread[src[i]]|video_spread[src[38400+i]]<<1|
	  video_spread[src[76800+i]]<<2|video_spread[src[115200+i]]<<3;
    if (!check || pixels!=dst[i]) {
      dst[i]=pixels;changed=TRUE;
    }
  }
  return changed;
}
