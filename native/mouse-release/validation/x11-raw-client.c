#include <X11/Xlib.h>
#include <X11/extensions/XInput2.h>
#include <X11/extensions/Xfixes.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
static int xerror(Display *d, XErrorEvent *e) { char b[256]; XGetErrorText(d,e->error_code,b,sizeof(b)); fprintf(stderr,"X error %s opcode=%d minor=%d\n",b,e->request_code,e->minor_code); return 0; }
int main(int argc,char **argv) {
    const char *r=getenv("XDG_RUNTIME_DIR");
    if(!getenv("MOUSE_RELEASE_PRIVATE_FIXTURE")||!r||(strncmp(r,"/fixture/runtime-",17) && strncmp(r,"/fixture/r-",11))) return 2;
    Display *d=XOpenDisplay(NULL); if(!d) return 2; XSetErrorHandler(xerror);
    Window root=DefaultRootWindow(d);
    Window w=XCreateSimpleWindow(d,root,0,0,360,220,0,0,0x205080);
    const char *title=argc>1?argv[1]:"X11_RAW_SOURCE";
    XStoreName(d,w,title); XSelectInput(d,w,ExposureMask|PointerMotionMask|ButtonPressMask|EnterWindowMask|LeaveWindowMask|FocusChangeMask);
    int opcode,base_event,base_error,major=2,minor=4;
    if(!XQueryExtension(d,"XInputExtension",&opcode,&base_event,&base_error)||XIQueryVersion(d,&major,&minor)!=Success) return 2;
    unsigned char bits[XIMaskLen(XI_LASTEVENT)]={0}; XISetMask(bits,XI_RawMotion);
    XIEventMask mask={XIAllMasterDevices,sizeof(bits),bits}; XISelectEvents(d,root,&mask,1);
    XMapWindow(d,w); XFlush(d);
    unsigned long raw=0,motion=0,buttons=0,enters=0,leaves=0,focus_in=0,focus_out=0;
    int running=1,locked=0,want_lock=0;
    int cooperative=argc>2 && !strcmp(argv[2],"cooperative");
    printf("READY %s XI=%d.%d window=0x%lx\n",title,major,minor,w); fflush(stdout);
    while(running) {
        while(XPending(d)) {
            XEvent ev; XNextEvent(d,&ev);
            if(ev.type==GenericEvent && ev.xcookie.extension==opcode && XGetEventData(d,&ev.xcookie)) {
                if(ev.xcookie.evtype==XI_RawMotion) raw++;
                XFreeEventData(d,&ev.xcookie);
            } else if(ev.type==MotionNotify) motion++;
            else if(ev.type==ButtonPress) buttons++;
            else if(ev.type==EnterNotify) enters++;
            else if(ev.type==LeaveNotify) leaves++;
            else if(ev.type==FocusIn) {
                focus_in++;
                Window focused; int revert; XGetInputFocus(d,&focused,&revert);
                if(cooperative && focused==w && want_lock && !locked) {
                    XFixesHideCursor(d,w);
                    locked=XGrabPointer(d,w,False,PointerMotionMask|ButtonPressMask|ButtonReleaseMask,GrabModeAsync,GrabModeAsync,w,None,CurrentTime)==GrabSuccess;
                    XFlush(d);
                }
            }
            else if(ev.type==FocusOut) {
                focus_out++;
                Window focused; int revert; XGetInputFocus(d,&focused,&revert);
                if(cooperative && focused!=w && locked) {
                    XUngrabPointer(d,CurrentTime); XFixesShowCursor(d,w); XFlush(d); locked=0;
                }
            }
        }
        struct pollfd fds[2]={{STDIN_FILENO,POLLIN,0},{ConnectionNumber(d),POLLIN,0}};
        if(poll(fds,2,5)>0 && (fds[0].revents&POLLIN)) {
            char c[128]; if(!fgets(c,sizeof(c),stdin)) break;
            if(!strncmp(c,"stats",5)) printf("STATS {\"title\":\"%s\",\"motion\":%lu,\"buttons\":%lu,\"raw\":%lu,\"enter\":%lu,\"leave\":%lu,\"focus_in\":%lu,\"focus_out\":%lu,\"relative\":%s}\n",title,motion,buttons,raw,enters,leaves,focus_in,focus_out,locked?"true":"false");
            else if(!strncmp(c,"lock",4)) {
                want_lock=1; XFixesHideCursor(d,w);
                int status=XGrabPointer(d,w,False,PointerMotionMask|ButtonPressMask|ButtonReleaseMask,GrabModeAsync,GrabModeAsync,w,None,CurrentTime);
                XSync(d,False); locked=status==GrabSuccess; printf("ACK lock=%d\n",status);
            } else if(!strncmp(c,"unlock",6)) { XUngrabPointer(d,CurrentTime); XFixesShowCursor(d,w); XSync(d,False); locked=0; want_lock=0; puts("ACK unlock"); }
            else if(!strncmp(c,"focus",5)) { Window focused; int revert; XGetInputFocus(d,&focused,&revert); printf("FOCUS {\"window\":\"0x%lx\",\"source\":\"0x%lx\",\"revert\":%d}\n",focused,w,revert); }
            else if(!strncmp(c,"quit",4)) running=0;
            fflush(stdout);
        }
    }
    XDestroyWindow(d,w); XCloseDisplay(d); return 0;
}
