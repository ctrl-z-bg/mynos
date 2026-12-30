/* A triangle by OpenGL ES 2 in a picture in memory: triangle OUT.ppm [size [frames]] */
#include <stdio.h>
#include <stdlib.h>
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
 int n=c>2?atoi(v[2]):256,f=c>3?atoi(v[3]):1,i;double t0=ms(),t1,t2,t3,t4;GLint ok;
 EGLDisplay d=eglGetPlatformDisplay(EGL_PLATFORM_SURFACELESS_MESA,EGL_DEFAULT_DISPLAY,0);EGLint a,b,k;EGLConfig g;
 if(!d)DIE("display");if(!eglInitialize(d,&a,&b))DIE("initialize");
 eglBindAPI(EGL_OPENGL_ES_API);
 EGLint ca[]={EGL_RENDERABLE_TYPE,EGL_OPENGL_ES2_BIT,EGL_SURFACE_TYPE,EGL_PBUFFER_BIT,EGL_NONE},xa[]={EGL_CONTEXT_CLIENT_VERSION,2,EGL_NONE};
 if(!eglChooseConfig(d,ca,&g,1,&k)||!k)DIE("config");
 EGLContext x=eglCreateContext(d,g,0,xa);if(!x)DIE("context");
 if(!eglMakeCurrent(d,0,0,x))DIE("current");
 printf("EGL %d.%d; %s; %s\n",a,b,glGetString(GL_RENDERER),glGetString(GL_VERSION));t1=ms();
 GLuint r,o,p=glCreateProgram();glGenRenderbuffers(1,&r);glBindRenderbuffer(GL_RENDERBUFFER,r);glRenderbufferStorage(GL_RENDERBUFFER,GL_RGBA8_OES,n,n);
 glGenFramebuffers(1,&o);glBindFramebuffer(GL_FRAMEBUFFER,o);glFramebufferRenderbuffer(GL_FRAMEBUFFER,GL_COLOR_ATTACHMENT0,GL_RENDERBUFFER,r);
 if(glCheckFramebufferStatus(GL_FRAMEBUFFER)!=GL_FRAMEBUFFER_COMPLETE){puts("framebuffer");return 1;}
 glAttachShader(p,sh(GL_VERTEX_SHADER,"attribute vec2 a;attribute vec3 k;varying vec3 q;void main(){q=k;gl_Position=vec4(a,0.,1.);}"));
 glAttachShader(p,sh(GL_FRAGMENT_SHADER,"precision mediump float;varying vec3 q;void main(){gl_FragColor=vec4(q,1.);}"));
 glBindAttribLocation(p,0,"a");glBindAttribLocation(p,1,"k");glLinkProgram(p);glGetProgramiv(p,GL_LINK_STATUS,&ok);if(!ok){puts("link");return 1;}
 glUseProgram(p);t2=ms();
 static const float V[]={0,.8f,1,0,0, -.8f,-.7f,0,1,0, .8f,-.7f,0,0,1};
 glVertexAttribPointer(0,2,GL_FLOAT,0,20,V);glVertexAttribPointer(1,3,GL_FLOAT,0,20,V+2);glEnableVertexAttribArray(0);glEnableVertexAttribArray(1);
 glViewport(0,0,n,n);unsigned char*m=malloc(n*n*4);
 for(i=0;i<f;i++){glClearColor(.1f,.1f,.2f,1);glClear(GL_COLOR_BUFFER_BIT);glDrawArrays(GL_TRIANGLES,0,3);glFinish();if(!i)t3=ms();}
 t4=ms();glReadPixels(0,0,n,n,GL_RGBA,GL_UNSIGNED_BYTE,m);
 if(glGetError())puts("a GL error");
 printf("ms: start %.1f, shaders %.1f, first frame %.1f",t1-t0,t2-t1,t3-t2);if(f>1)printf(", then %.3f each",(t4-t3)/(f-1));puts("");
 FILE*w=fopen(v[1],"wb");if(!w){perror(v[1]);return 1;}fprintf(w,"P6\n%d %d\n255\n",n,n);for(i=n-1;i>=0;i--)for(k=0;k<n;k++)fwrite(m+(i*n+k)*4,1,3,w);fclose(w);return 0;}
