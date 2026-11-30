#define _GNU_SOURCE
#include <wayland-client.h>
#include <xkbcommon/xkbcommon.h>
#include <linux/input-event-codes.h>
#include <sys/mman.h>
#include <unistd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <time.h>
#include "wlr-virtual-pointer-unstable-v1-client.h"
#include "virtual-keyboard-unstable-v1-client.h"

static struct zwlr_virtual_pointer_manager_v1 *pointer_manager;
static struct zwp_virtual_keyboard_manager_v1 *keyboard_manager;
static struct wl_seat *seat;
static uint32_t stamp(void) {
    struct timespec now; clock_gettime(CLOCK_MONOTONIC, &now);
    return (uint32_t)(now.tv_sec * 1000 + now.tv_nsec / 1000000);
}
static void global(void *data, struct wl_registry *registry, uint32_t name, const char *interface, uint32_t version) {
    (void)data;
    if (!strcmp(interface,"zwlr_virtual_pointer_manager_v1"))
        pointer_manager=wl_registry_bind(registry,name,&zwlr_virtual_pointer_manager_v1_interface,version<2?version:2);
    if (!strcmp(interface,"zwp_virtual_keyboard_manager_v1"))
        keyboard_manager=wl_registry_bind(registry,name,&zwp_virtual_keyboard_manager_v1_interface,1);
    if (!strcmp(interface,"wl_seat") && !seat)
        seat=wl_registry_bind(registry,name,&wl_seat_interface,version<7?version:7);
}
static void removed(void *data,struct wl_registry *registry,uint32_t name) {(void)data;(void)registry;(void)name;}
static const struct wl_registry_listener registry_listener={global,removed};
int main(void) {
    const char *runtime=getenv("XDG_RUNTIME_DIR");
    if (!getenv("MOUSE_RELEASE_PRIVATE_FIXTURE") || !runtime || (strncmp(runtime,"/fixture/runtime-",17) && strncmp(runtime,"/fixture/r-",11))) {
        fprintf(stderr,"Refusing input outside private fixture runtime\n"); return 2;
    }
    struct wl_display *display=wl_display_connect(NULL);
    if(!display) { perror("private wayland connect"); return 2; }
    struct wl_registry *registry=wl_display_get_registry(display);
    wl_registry_add_listener(registry,&registry_listener,NULL);
    wl_display_roundtrip(display);
    if(!pointer_manager || !seat) { fprintf(stderr,"virtual pointer/seat missing\n"); return 2; }
    struct zwlr_virtual_pointer_v1 *pointer=zwlr_virtual_pointer_manager_v1_create_virtual_pointer(pointer_manager,seat);
    struct zwp_virtual_keyboard_v1 *keyboard=NULL;
    if(keyboard_manager) {
        keyboard=zwp_virtual_keyboard_manager_v1_create_virtual_keyboard(keyboard_manager,seat);
        struct xkb_context *context=xkb_context_new(XKB_CONTEXT_NO_FLAGS);
        struct xkb_rule_names names={0}; names.layout="us";
        struct xkb_keymap *map=xkb_keymap_new_from_names(context,&names,XKB_KEYMAP_COMPILE_NO_FLAGS);
        char *text=xkb_keymap_get_as_string(map,XKB_KEYMAP_FORMAT_TEXT_V1);
        int fd=memfd_create("private-keymap",MFD_CLOEXEC);
        size_t len=strlen(text)+1; ftruncate(fd,len); write(fd,text,len);
        zwp_virtual_keyboard_v1_keymap(keyboard,WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1,fd,len);
        close(fd); free(text); xkb_keymap_unref(map); xkb_context_unref(context);
    }
    wl_display_roundtrip(display);
    printf("READY virtual-input keyboard=%d\n",keyboard!=NULL); fflush(stdout);
    unsigned long held_buttons=0;
    char line[256];
    while(fgets(line,sizeof(line),stdin)) {
        double x,y; unsigned width,height,button;
        if(sscanf(line,"abs %lf %lf %u %u",&x,&y,&width,&height)==4) {
            zwlr_virtual_pointer_v1_motion_absolute(pointer,stamp(),(uint32_t)x,(uint32_t)y,width,height);
            zwlr_virtual_pointer_v1_frame(pointer);
        } else if(sscanf(line,"rel %lf %lf",&x,&y)==2) {
            zwlr_virtual_pointer_v1_motion(pointer,stamp(),wl_fixed_from_double(x),wl_fixed_from_double(y));
            zwlr_virtual_pointer_v1_frame(pointer);
        } else if(sscanf(line,"click %u",&button)==1) {
            zwlr_virtual_pointer_v1_button(pointer,stamp(),button,WL_POINTER_BUTTON_STATE_PRESSED);
            zwlr_virtual_pointer_v1_frame(pointer); wl_display_roundtrip(display); usleep(20000);
            zwlr_virtual_pointer_v1_button(pointer,stamp(),button,WL_POINTER_BUTTON_STATE_RELEASED);
            zwlr_virtual_pointer_v1_frame(pointer);
        } else if(sscanf(line,"press %u",&button)==1) {
            zwlr_virtual_pointer_v1_button(pointer,stamp(),button,WL_POINTER_BUTTON_STATE_PRESSED);
            zwlr_virtual_pointer_v1_frame(pointer); held_buttons++;
        } else if(sscanf(line,"release %u",&button)==1) {
            zwlr_virtual_pointer_v1_button(pointer,stamp(),button,WL_POINTER_BUTTON_STATE_RELEASED);
            zwlr_virtual_pointer_v1_frame(pointer); if(held_buttons)held_buttons--;
        } else if(!strncmp(line,"esc",3) && keyboard) {
            zwp_virtual_keyboard_v1_key(keyboard,stamp(),KEY_ESC,WL_KEYBOARD_KEY_STATE_PRESSED);
            wl_display_roundtrip(display); usleep(10000);
            zwp_virtual_keyboard_v1_key(keyboard,stamp(),KEY_ESC,WL_KEYBOARD_KEY_STATE_RELEASED);
        } else if(!strncmp(line,"quit",4)) break;
        else { printf("ERROR invalid-command\n"); fflush(stdout); continue; }
        if(wl_display_roundtrip(display)<0) { fprintf(stderr,"private display stopped\n"); break; }
        printf("DONE %s",line); fflush(stdout);
    }
    if(keyboard) zwp_virtual_keyboard_v1_destroy(keyboard);
    zwlr_virtual_pointer_v1_destroy(pointer); wl_display_flush(display); wl_display_disconnect(display);
    return 0;
}
