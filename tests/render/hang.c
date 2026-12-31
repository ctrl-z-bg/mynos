/* A shader that never ends: the 3D engine must be taken back from it, this
   program told, the others go on. hang [N]: N such jobs (1). By the
   processor (softpipe) it never ends: not for that */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#define EGL_EGLEXT_PROTOTYPES
#define GL_GLEXT_PROTOTYPES
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES2/gl2.h>
#include <GLES2/gl2ext.h>
static double ms(void){struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return t.tv_sec*1e3+t.tv_nsec/1e6;}
static GLuint sh(GLenum k,const char*s){GLint ok;char l[500];GLuint n=glCreateShader(k);glShaderSource(n,1,&s,0);glCompileShader(n);
 glGetShaderiv(n,GL_COMPILE_STATUS,&ok);if(!ok){glGetShaderInfoLog(n,500,0,l);printf("shader: %s\n",l);exit(1);}return n;}
#define DIE(w) do{printf("%s: EGL %x\n",w,eglGetError());return 1;}while(0)
int main(int c,char**v){
 int n=64,f=c>1?atoi(v[1]):1,i;double t1;GLint ok;
 EGLDisplay d=eglGetPlatformDisplay(EGL_PLATFORM_SURFACELESS_MESA,EGL_DEFAULT_DISPLAY,0);EGLint a,b,k;EGLConfig g;
 if(!d)DIE("display");if(!eglInitialize(d,&a,&b))DIE("initialize");
 eglBindAPI(EGL_OPENGL_ES_API);
 EGLint ca[]={EGL_RENDERABLE_TYPE,EGL_OPENGL_ES2_BIT,EGL_SURFACE_TYPE,EGL_PBUFFER_BIT,EGL_NONE},xa[]={EGL_CONTEXT_CLIENT_VERSION,2,EGL_NONE};
 if(!eglChooseConfig(d,ca,&g,1,&k)||!k)DIE("config");
 EGLContext x=eglCreateContext(d,g,0,xa);if(!x)DIE("context");
 if(!eglMakeCurrent(d,0,0,x))DIE("current");
 printf("EGL %d.%d; %s; %s\n",a,b,glGetString(GL_RENDERER),glGetString(GL_VERSION));
 if(strstr((const char*)glGetString(GL_RENDERER),"softpipe")){puts("hang: the processor draws: not tried");return 0;}
 GLuint r,o,p=glCreateProgram();glGenRenderbuffers(1,&r);glBindRenderbuffer(GL_RENDERBUFFER,r);glRenderbufferStorage(GL_RENDERBUFFER,GL_RGBA8_OES,n,n);
 glGenFramebuffers(1,&o);glBindFramebuffer(GL_FRAMEBUFFER,o);glFramebufferRenderbuffer(GL_FRAMEBUFFER,GL_COLOR_ATTACHMENT0,GL_RENDERBUFFER,r);glViewport(0,0,n,n);
 glAttachShader(p,sh(GL_VERTEX_SHADER,"attribute vec2 a;void main(){gl_Position=vec4(a,0.,1.);}"));
 glAttachShader(p,sh(GL_FRAGMENT_SHADER,"precision highp float;uniform float u;void main(){float x=u;while(x<2.)x=x*u;gl_FragColor=vec4(x);}"));
 glBindAttribLocation(p,0,"a");glLinkProgram(p);glGetProgramiv(p,GL_LINK_STATUS,&ok);if(!ok){puts("link");return 1;}
 glUseProgram(p);glUniform1f(glGetUniformLocation(p,"u"),1.f);
 static const float V[]={-1,-1,3,-1,-1,3};glVertexAttribPointer(0,2,GL_FLOAT,0,8,V);glEnableVertexAttribArray(0);
 for(i=0;i<f;i++){t1=ms();glDrawArrays(GL_TRIANGLES,0,3);glFinish();printf("job %d: back after %.0f ms, GL error %x\n",i,ms()-t1,glGetError());fflush(stdout);}
 return 0;}
