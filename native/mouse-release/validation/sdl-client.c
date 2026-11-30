#include <SDL3/SDL.h>
#include <X11/Xlib.h>
#include <X11/extensions/XInput2.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int main(int argc,char **argv) {
    const char *runtime=getenv("XDG_RUNTIME_DIR");
    if (!getenv("MOUSE_RELEASE_PRIVATE_FIXTURE") || !runtime || (strncmp(runtime,"/fixture/runtime-",17) && strncmp(runtime,"/fixture/r-",11))) {
        fprintf(stderr,"Refusing window/capture outside private fixture runtime\n"); return 2;
    }
    const char *title=argc>1?argv[1]:"FIXTURE";
    int want_lock=argc>2 && !strcmp(argv[2],"lock");
    SDL_SetHint(SDL_HINT_MOUSE_FOCUS_CLICKTHROUGH,"1");
    if(!SDL_Init(SDL_INIT_VIDEO)) { fprintf(stderr,"SDL init: %s\n",SDL_GetError()); return 2; }
    SDL_Window *window=SDL_CreateWindow(title,360,220,0);
    if(!window) { fprintf(stderr,"SDL window: %s\n",SDL_GetError()); return 2; }
    SDL_Renderer *renderer=SDL_CreateRenderer(window,"software");
    if(!renderer) { fprintf(stderr,"SDL render: %s\n",SDL_GetError()); return 2; }
    SDL_SetRenderDrawColor(renderer,40,80,120,255); SDL_RenderClear(renderer); SDL_RenderPresent(renderer);
    Display *raw_display=NULL;
    int raw_opcode=0,base_event,base_error;
    if(!strcmp(SDL_GetCurrentVideoDriver(),"x11")) {
        raw_display=XOpenDisplay(NULL);
        int major=2,minor=0;
        if(raw_display && XQueryExtension(raw_display,"XInputExtension",&raw_opcode,&base_event,&base_error)
            && XIQueryVersion(raw_display,&major,&minor)==Success) {
            unsigned char bits[(XI_LASTEVENT+7)/8]={0};
            XISetMask(bits,XI_RawMotion);
            XIEventMask mask={XIAllDevices,sizeof(bits),bits};
            XISelectEvents(raw_display,DefaultRootWindow(raw_display),&mask,1); XFlush(raw_display);
        }
    }
    int locked=SDL_SetWindowRelativeMouseMode(window,want_lock);
    printf("READY %s driver=%s lock-request=%d accepted=%d\n",title,SDL_GetCurrentVideoDriver(),want_lock,locked); fflush(stdout);
    unsigned long motion=0,buttons=0,raw=0,enters=0,leaves=0,focus_in=0,focus_out=0;
    int running=1;
    while(running) {
        SDL_Event event;
        while(SDL_PollEvent(&event)) {
            if(event.type==SDL_EVENT_MOUSE_MOTION) motion++;
            else if(event.type==SDL_EVENT_MOUSE_BUTTON_DOWN) buttons++;
            else if(event.type==SDL_EVENT_WINDOW_MOUSE_ENTER) enters++;
            else if(event.type==SDL_EVENT_WINDOW_MOUSE_LEAVE) leaves++;
            else if(event.type==SDL_EVENT_WINDOW_FOCUS_GAINED) focus_in++;
            else if(event.type==SDL_EVENT_WINDOW_FOCUS_LOST) focus_out++;
            else if(event.type==SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED || event.type==SDL_EVENT_WINDOW_EXPOSED) {
                SDL_SetRenderDrawColor(renderer,40,80,120,255); SDL_RenderClear(renderer); SDL_RenderPresent(renderer);
            }
            else if(event.type==SDL_EVENT_QUIT) running=0;
        }
        if(raw_display) while(XPending(raw_display)) {
            XEvent xevent; XNextEvent(raw_display,&xevent);
            if(xevent.type==GenericEvent && xevent.xcookie.extension==raw_opcode
                && XGetEventData(raw_display,&xevent.xcookie)) {
                if(xevent.xcookie.evtype==XI_RawMotion) raw++;
                XFreeEventData(raw_display,&xevent.xcookie);
            }
        }
        struct pollfd input={STDIN_FILENO,POLLIN,0};
        if(poll(&input,1,0)>0 && (input.revents&POLLIN)) {
            char command[128];
            if(!fgets(command,sizeof(command),stdin)) break;
            if(!strncmp(command,"stats",5)) {
                printf("STATS {\"title\":\"%s\",\"motion\":%lu,\"buttons\":%lu,\"raw\":%lu,\"enter\":%lu,\"leave\":%lu,\"focus_in\":%lu,\"focus_out\":%lu,\"relative\":%s}\n",title,motion,buttons,raw,enters,leaves,focus_in,focus_out,SDL_GetWindowRelativeMouseMode(window)?"true":"false");
            } else if(!strncmp(command,"lock",4)) {
                printf("ACK lock=%d\n",SDL_SetWindowRelativeMouseMode(window,true));
            } else if(!strncmp(command,"unlock",6)) {
                printf("ACK unlock=%d\n",SDL_SetWindowRelativeMouseMode(window,false));
            } else if(!strncmp(command,"quit",4)) break;
            fflush(stdout);
        }
        SDL_Delay(2);
    }
    if(raw_display) XCloseDisplay(raw_display);
    SDL_DestroyRenderer(renderer); SDL_DestroyWindow(window); SDL_Quit();
    return 0;
}
