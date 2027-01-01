/* OpenGL ES 3.1 past a triangle, each result checked: a texture and its
   smaller copies, a compute shader, a scene of a million triangles */
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#define EGL_EGLEXT_PROTOTYPES
#define GL_GLEXT_PROTOTYPES
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES3/gl31.h>
#include <GLES2/gl2ext.h>
static double ms(void){struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return t.tv_sec*1e3+t.tv_nsec/1e6;}
static GLuint sh(GLenum k,const char*s){GLint ok;char l[500];GLuint n=glCreateShader(k);glShaderSource(n,1,&s,0);glCompileShader(n);
 glGetShaderiv(n,GL_COMPILE_STATUS,&ok);if(!ok){glGetShaderInfoLog(n,500,0,l);printf("shader: %s\n",l);exit(1);}return n;}
#define DIE(w) do{printf("%s: EGL %x\n",w,eglGetError());return 1;}while(0)
int main(int c,char**v){
 int n=512,i,bad=0;double t0=ms(),t1;(void)c;(void)v;(void)t0;
 EGLDisplay d=eglGetPlatformDisplay(EGL_PLATFORM_SURFACELESS_MESA,EGL_DEFAULT_DISPLAY,0);EGLint a,b,k;EGLConfig g;
 if(!d)DIE("display");if(!eglInitialize(d,&a,&b))DIE("initialize");
 eglBindAPI(EGL_OPENGL_ES_API);
 EGLint ca[]={EGL_RENDERABLE_TYPE,EGL_OPENGL_ES2_BIT,EGL_SURFACE_TYPE,EGL_PBUFFER_BIT,EGL_NONE},xa[]={EGL_CONTEXT_CLIENT_VERSION,3,EGL_NONE};
 if(!eglChooseConfig(d,ca,&g,1,&k)||!k)DIE("config");
 EGLContext x=eglCreateContext(d,g,0,xa);if(!x)DIE("context");
 if(!eglMakeCurrent(d,0,0,x))DIE("current");
 printf("EGL %d.%d; %s; %s\n",a,b,glGetString(GL_RENDERER),glGetString(GL_VERSION));t1=ms();
 GLuint r,o,p,tx,q,u;unsigned char*m=malloc(n*n*4);
 glGenRenderbuffers(1,&r);glBindRenderbuffer(GL_RENDERBUFFER,r);glRenderbufferStorage(GL_RENDERBUFFER,GL_RGBA8,n,n);
 glGenFramebuffers(1,&o);glBindFramebuffer(GL_FRAMEBUFFER,o);glFramebufferRenderbuffer(GL_FRAMEBUFFER,GL_COLOR_ATTACHMENT0,GL_RENDERBUFFER,r);glViewport(0,0,n,n);
 /* 1: a 512 texture, left half red, right half blue; its mipmap level 9 (1 x 1) is their mean */
 unsigned*px=malloc(n*n*4);for(i=0;i<n*n;i++)px[i]=i%n<n/2?0xFF0000FF:0xFFFF0000;
 glGenTextures(1,&tx);glBindTexture(GL_TEXTURE_2D,tx);glTexImage2D(GL_TEXTURE_2D,0,GL_RGBA8,n,n,0,GL_RGBA,GL_UNSIGNED_BYTE,px);glGenerateMipmap(GL_TEXTURE_2D);
 glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MIN_FILTER,GL_NEAREST_MIPMAP_NEAREST);glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MAG_FILTER,GL_NEAREST);
 p=glCreateProgram();glAttachShader(p,sh(GL_VERTEX_SHADER,"#version 300 es\nout vec2 t;void main(){vec2 a=vec2(gl_VertexID&1,gl_VertexID>>1);t=a;gl_Position=vec4(a*2.-1.,0.,1.);}"));
 glAttachShader(p,sh(GL_FRAGMENT_SHADER,"#version 300 es\nprecision highp float;in vec2 t;uniform float l;uniform sampler2D s;out vec4 c;void main(){c=textureLod(s,t,l);}"));glLinkProgram(p);glUseProgram(p);
 u=glGetUniformLocation(p,"l");
 for(k=0;k<2;k++){int w=0;glUniform1f(u,k?9.f:0.f);glDrawArrays(GL_TRIANGLE_STRIP,0,4);glReadPixels(0,0,n,n,GL_RGBA,GL_UNSIGNED_BYTE,m);
  for(i=0;i<n*n;i++){int R=m[4*i],B=m[4*i+2];if(k?abs(R-128)>2||abs(B-128)>2:((unsigned*)m)[i]!=px[i])w++;}
  printf("texture, level %d: %d pixels wrong\n",k?9:0,w);bad+=w;}
 /* 2: a compute shader: 65536 numbers (OpenGL ES 3.1's; Ivy Bridge has 3.0) */
 GLint ok2,mj=0,mn=0;glGetIntegerv(GL_MAJOR_VERSION,&mj);glGetIntegerv(GL_MINOR_VERSION,&mn);
 if(mj*10+mn<31)puts("compute: not in this OpenGL ES");else{
 p=glCreateProgram();glAttachShader(p,sh(GL_COMPUTE_SHADER,"#version 310 es\nlayout(local_size_x=64)in;layout(std430,binding=0)buffer B{uint d[];};void main(){uint i=gl_GlobalInvocationID.x;uint x=i;for(int k=0;k<50;k++)x=x*1664525u+1013904223u;d[i]=x^d[i];}"));
 glLinkProgram(p);glGetProgramiv(p,GL_LINK_STATUS,&ok2);if(!ok2){puts("compute: link");return 1;}glUseProgram(p);
 unsigned*in=malloc(65536*4);for(i=0;i<65536;i++)in[i]=i*7u;
 glGenBuffers(1,&q);glBindBufferBase(GL_SHADER_STORAGE_BUFFER,0,q);glBufferData(GL_SHADER_STORAGE_BUFFER,65536*4,in,GL_DYNAMIC_COPY);
 t1=ms();glDispatchCompute(1024,1,1);glMemoryBarrier(GL_ALL_BARRIER_BITS);unsigned*re=glMapBufferRange(GL_SHADER_STORAGE_BUFFER,0,65536*4,GL_MAP_READ_BIT);
 {int w=0;for(i=0;re&&i<65536;i++){unsigned x=i;for(k=0;k<50;k++)x=x*1664525u+1013904223u;w+=re[i]!=(x^in[i]);}if(!re)w=1;printf("compute: %d of 65536 wrong, %.1f ms\n",w,ms()-t1);bad+=w;}glUnmapBuffer(GL_SHADER_STORAGE_BUFFER);}
 /* 3: 512 x 512 squares of a pixel, two triangles each, four times over: the last one's colours stay */
 p=glCreateProgram();glAttachShader(p,sh(GL_VERTEX_SHADER,"#version 300 es\nflat out uint q;void main(){int s=gl_VertexID/6,k=gl_VertexID%6;ivec2 c=ivec2(k==1||k==3||k==4,k==2||k==4||k==5);ivec2 a=ivec2(s%512,(s/512)%512);q=uint(s);gl_Position=vec4(vec2(a+c)/256.-1.,0.,1.);}"));
 glAttachShader(p,sh(GL_FRAGMENT_SHADER,"#version 300 es\nprecision highp float;precision highp int;flat in uint q;out vec4 c;void main(){c=vec4(float(q&255u),float((q>>8)&255u),float(q>>16),255.)/255.;}"));glLinkProgram(p);glUseProgram(p);
 glClearColor(1,1,1,1);glClear(GL_COLOR_BUFFER_BIT);t1=ms();glDrawArrays(GL_TRIANGLES,0,512*512*6*4);glReadPixels(0,0,n,n,GL_RGBA,GL_UNSIGNED_BYTE,m);
 {int w=0;for(i=0;i<n*n;i++){unsigned s=i+3*n*n;if(((unsigned*)m)[i]!=(0xFF000000|s)&&!w++)printf("at %d: %08x, not %08x\n",i,((unsigned*)m)[i],0xFF000000|s);}printf("2 million triangles: %d pixels wrong, %.1f ms\n",w,ms()-t1);bad+=w;}
 /* 4: depth: a green square at the middle's depth, then a red one slanting through it: red in front on the left */
 {GLuint z;int w=0;glGenRenderbuffers(1,&z);glBindRenderbuffer(GL_RENDERBUFFER,z);glRenderbufferStorage(GL_RENDERBUFFER,GL_DEPTH_COMPONENT24,n,n);
  glFramebufferRenderbuffer(GL_FRAMEBUFFER,GL_DEPTH_ATTACHMENT,GL_RENDERBUFFER,z);
  p=glCreateProgram();glAttachShader(p,sh(GL_VERTEX_SHADER,"#version 300 es\nuniform float k;void main(){vec2 a=vec2(gl_VertexID&1,gl_VertexID>>1)*2.-1.;gl_Position=vec4(a,a.x*k,1.);}"));
  glAttachShader(p,sh(GL_FRAGMENT_SHADER,"#version 300 es\nprecision highp float;uniform float k;out vec4 c;void main(){c=k>0.?vec4(1,0,0,1):vec4(0,1,0,1);}"));glLinkProgram(p);glUseProgram(p);
  u=glGetUniformLocation(p,"k");glEnable(GL_DEPTH_TEST);glClear(GL_COLOR_BUFFER_BIT|GL_DEPTH_BUFFER_BIT);
  for(k=0;k<2;k++){glUniform1f(u,k?.9f:0.f);glDrawArrays(GL_TRIANGLE_STRIP,0,4);}
  glReadPixels(0,0,n,n,GL_RGBA,GL_UNSIGNED_BYTE,m);for(i=0;i<n*n;i++)w+=((unsigned*)m)[i]!=(i%n<n/2?0xFF0000FFu:0xFF00FF00u);
  printf("depth: %d pixels wrong\n",w);bad+=w;}
 printf("GL error %x; %s\n",glGetError(),bad?"WRONG":"all right");return bad!=0;}
