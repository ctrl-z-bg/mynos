/* A triangle by OpenGL ES 2, turning, in a window of MyNOS's by EGL
   (mynos_egl.h; no X): window SECONDS [size]. Half way the window's
   picture halves: a resize */
#include <math.h>
#include <string.h>
#include <mynos.h>
#include <mynos_wire.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#define EGL_NO_X11
#include <EGL/egl.h>
#include <GLES2/gl2.h>
#include "mynos_egl.h"
static double ms(void){struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return t.tv_sec*1e3+t.tv_nsec/1e6;}
static GLuint sh(GLenum k,const char*s){GLint ok;char l[500];GLuint n=glCreateShader(k);glShaderSource(n,1,&s,0);glCompileShader(n);
 glGetShaderiv(n,GL_COMPILE_STATUS,&ok);if(!ok){glGetShaderInfoLog(n,500,0,l);printf("shader: %s\n",l);exit(1);}return n;}
static int port;
static int ask(wire_writer*w,void*sh,unsigned z,long long*out){int c=mynos_connectToPort(port),ok=-1;mynos_msg_t*m;wire_reader r;
 if(c>=0&&mynos_send(c,w->buf,w->len,0)>=0&&(!sh||mynos_send(c,sh,z,MYNOS_IPC_SHARED)>=0)&&mynos_recv(c,&m,0,0)>=0){
  wire_reader_init(&r,m->start,m->size);ok=wire_get_int(&r)==0?0:-1;if(!ok&&out)*out=wire_get_int(&r);mynos_freeMsg(&m);}
 if(c>=0)mynos_freeChannel(c);wire_writer_free(w);return ok;}
static void req(wire_writer*w,int k){wire_writer_init(w);wire_put_cstring(w,"display/1");wire_put_int(w,k);}
#define DIE(w) do{printf("%s: EGL %x\n",w,eglGetError());return 1;}while(0)
static long long win;
static int show(struct mynos_egl_window*e){wire_writer w;req(&w,3);wire_put_int(&w,win);wire_put_int(&w,0);wire_put_int(&w,0);
 wire_put_int(&w,e->width);wire_put_int(&w,e->height);return ask(&w,0,0,0);}
int main(int c,char**v){
 int n=c>2?atoi(v[2]):480,sec=c>1?atoi(v[1]):10,f=0,half=0;double t1,t2,t3,gl=0,cp=0;GLint ok;EGLint a,b,k;EGLConfig g;EGLSurface s;wire_writer w;
 EGLDisplay d=eglGetDisplay(EGL_DEFAULT_DISPLAY);
 if(!d)DIE("display");if(!eglInitialize(d,&a,&b))DIE("initialize");
 eglBindAPI(EGL_OPENGL_ES_API);
 EGLint ca[]={EGL_RENDERABLE_TYPE,EGL_OPENGL_ES2_BIT,EGL_SURFACE_TYPE,EGL_WINDOW_BIT,EGL_RED_SIZE,8,EGL_GREEN_SIZE,8,EGL_BLUE_SIZE,8,EGL_NONE},
  xa[]={EGL_CONTEXT_CLIENT_VERSION,2,EGL_NONE};
 if(!eglChooseConfig(d,ca,&g,1,&k)||!k)DIE("config");
 unsigned*px=aligned_alloc(4096,(n*n*4+4095)&~4095);memset(px,0,n*n*4);
 if((port=mynos_registryLookUp("display"))<0){puts("no display");return 1;}
 req(&w,1);wire_put_cstring(&w,"OpenGL ES on MyNOS");wire_put_int(&w,n);wire_put_int(&w,n);if(ask(&w,0,0,&win)<0){puts("no window");return 1;}
 req(&w,2);wire_put_int(&w,win);if(ask(&w,px,n*n*4,0)<0){puts("no pixels");return 1;}
 struct mynos_egl_window e={sizeof e,n,n,n*4,px,show,0};
 if(!(s=eglCreateWindowSurface(d,g,MYNOS_EGL_WINDOW(&e),0)))DIE("surface");
 EGLContext x=eglCreateContext(d,g,0,xa);if(!x)DIE("context");
 if(!eglMakeCurrent(d,s,s,x))DIE("current");
 printf("EGL %d.%d; %s; %s\n",a,b,glGetString(GL_RENDERER),glGetString(GL_VERSION));
 GLuint p=glCreateProgram();
 glAttachShader(p,sh(GL_VERTEX_SHADER,"uniform float t;attribute vec2 a;attribute vec3 k;varying vec3 q;void main(){q=k;float c=cos(t),s=sin(t);gl_Position=vec4(a.x*c-a.y*s,a.x*s+a.y*c,0.,1.);}"));
 glAttachShader(p,sh(GL_FRAGMENT_SHADER,"precision mediump float;varying vec3 q;void main(){gl_FragColor=vec4(q,1.);}"));
 glBindAttribLocation(p,0,"a");glBindAttribLocation(p,1,"k");glLinkProgram(p);glGetProgramiv(p,GL_LINK_STATUS,&ok);if(!ok){puts("link");return 1;}
 glUseProgram(p);
 static const float V[]={0,.8f,1,0,0, -.8f,-.7f,0,1,0, .8f,-.7f,0,0,1};
 glVertexAttribPointer(0,2,GL_FLOAT,0,20,V);glVertexAttribPointer(1,3,GL_FLOAT,0,20,V+2);glEnableVertexAttribArray(0);glEnableVertexAttribArray(1);
 GLint ut=glGetUniformLocation(p,"t");t1=ms();
 while((t2=ms())-t1<sec*1e3){
  if(!half&&t2-t1>sec*500){               /* the first frame of the new size: its corners looked at */
   half=1;e.width=e.height=n/2;
   if(!eglSwapBuffers(d,s))DIE("swap");
   glViewport(0,0,n/2,n/2);glUniform1f(ut,0);glClearColor(0,0,1,1);glClear(GL_COLOR_BUFFER_BIT);glDrawArrays(GL_TRIANGLES,0,3);
   if(!eglSwapBuffers(d,s))DIE("swap");
   #define P(x,y) (px[(y)*n+(x)]&0xFFFFFF)
   unsigned q=P(n/4,n/4*2/5);              /* (under the top corner: red) */
   printf("resized: %s (%06x %06x %06x)\n",P(0,0)==255&&P(n/2-1,n/2-1)==255&&(q>>16)>150&&(q&255)<100?"right":"WRONG",P(0,0),P(n/2-1,n/2-1),q);}
  else glViewport(0,0,e.width,e.height);
  glUniform1f(ut,(float)((t2-t1)/1000));glClearColor(.1f,.1f,.2f,1);glClear(GL_COLOR_BUFFER_BIT);glDrawArrays(GL_TRIANGLES,0,3);glFinish();t3=ms();gl+=t3-t2;
  if(!eglSwapBuffers(d,s)){printf("the window closed (EGL %x)\n",eglGetError());break;}
  cp+=ms()-t3;f++;}
 t2=ms();printf("%d frames, %.1f a second; ms a frame: drawing %.2f, showing %.2f%s\n",f,f/(t2-t1)*1e3,gl/f,cp/f,glGetError()?"; a GL error":"");return 0;}
