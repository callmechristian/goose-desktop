#define _GNU_SOURCE
#include <wayland-client.h>
#include <sys/mman.h>
#include <poll.h>
#include <unistd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include "generated/xdg-shell-client.h"
#include "generated/pointer-constraints-client.h"
#include "generated/relative-pointer-client.h"
static struct wl_display *display;
static struct wl_compositor *compositor;
static struct wl_shm *shm;
static struct xdg_wm_base *shell;
static struct wl_pointer *pointer;
static struct wl_keyboard *keyboard;
static struct zwp_pointer_constraints_v1 *constraints;
static struct zwp_relative_pointer_manager_v1 *relative_manager;
static struct zwp_locked_pointer_v1 *lock;
static struct wl_surface *surface;
static struct wl_buffer *buffer;
static unsigned long motion,buttons,button_ups,raw,enters,leaves,focus_in,focus_out,locks,unlocks;
static int configured,running=1,active_lock;
static void noop(void *d,struct wl_pointer *p) {(void)d;(void)p;}
static void enter(void *d,struct wl_pointer *p,uint32_t serial,struct wl_surface *s,wl_fixed_t x,wl_fixed_t y) {(void)d;(void)p;(void)serial;(void)s;(void)x;(void)y;enters++;}
static void leave(void *d,struct wl_pointer *p,uint32_t serial,struct wl_surface *s) {(void)d;(void)p;(void)serial;(void)s;leaves++;}
static void p_motion(void *d,struct wl_pointer *p,uint32_t t,wl_fixed_t x,wl_fixed_t y) {(void)d;(void)p;(void)t;(void)x;(void)y;motion++;}
static void p_button(void *d,struct wl_pointer *p,uint32_t s,uint32_t t,uint32_t b,uint32_t state) {(void)d;(void)p;(void)s;(void)t;(void)b;if(state)buttons++;else button_ups++;}
static void p_axis(void *d,struct wl_pointer *p,uint32_t t,uint32_t a,wl_fixed_t v) {(void)d;(void)p;(void)t;(void)a;(void)v;}
static void p_source(void *d,struct wl_pointer *p,uint32_t a) {(void)d;(void)p;(void)a;}
static void p_stop(void *d,struct wl_pointer *p,uint32_t t,uint32_t a) {(void)d;(void)p;(void)t;(void)a;}
static void p_discrete(void *d,struct wl_pointer *p,uint32_t a,int32_t v) {(void)d;(void)p;(void)a;(void)v;}
static const struct wl_pointer_listener p_listener={.enter=enter,.leave=leave,.motion=p_motion,.button=p_button,.axis=p_axis,.frame=noop,.axis_source=p_source,.axis_stop=p_stop,.axis_discrete=p_discrete};
static void k_map(void *d,struct wl_keyboard *k,uint32_t f,int32_t fd,uint32_t size) {(void)d;(void)k;(void)f;(void)size;close(fd);}
static void k_enter(void *d,struct wl_keyboard *k,uint32_t s,struct wl_surface *w,struct wl_array *a) {(void)d;(void)k;(void)s;(void)w;(void)a;focus_in++;}
static void k_leave(void *d,struct wl_keyboard *k,uint32_t s,struct wl_surface *w) {(void)d;(void)k;(void)s;(void)w;focus_out++;}
static void k_key(void *d,struct wl_keyboard *k,uint32_t s,uint32_t t,uint32_t key,uint32_t state) {(void)d;(void)k;(void)s;(void)t;(void)key;(void)state;}
static void k_mod(void *d,struct wl_keyboard *k,uint32_t s,uint32_t a,uint32_t b,uint32_t c,uint32_t g) {(void)d;(void)k;(void)s;(void)a;(void)b;(void)c;(void)g;}
static void k_repeat(void *d,struct wl_keyboard *k,int32_t r,int32_t delay) {(void)d;(void)k;(void)r;(void)delay;}
static const struct wl_keyboard_listener k_listener={k_map,k_enter,k_leave,k_key,k_mod,k_repeat};
static void locked(void *d,struct zwp_locked_pointer_v1 *p) {(void)d;(void)p;locks++;active_lock=1;}
static void unlocked(void *d,struct zwp_locked_pointer_v1 *p) {(void)d;(void)p;unlocks++;active_lock=0;}
static const struct zwp_locked_pointer_v1_listener lock_listener={locked,unlocked};
static void r_motion(void *d,struct zwp_relative_pointer_v1 *p,uint32_t hi,uint32_t lo,wl_fixed_t dx,wl_fixed_t dy,wl_fixed_t ux,wl_fixed_t uy) {(void)d;(void)p;(void)hi;(void)lo;(void)dx;(void)dy;(void)ux;(void)uy;raw++;}
static const struct zwp_relative_pointer_v1_listener r_listener={r_motion};
static void ping(void *d,struct xdg_wm_base *b,uint32_t s) {(void)d;xdg_wm_base_pong(b,s);}
static const struct xdg_wm_base_listener shell_listener={ping};
static void global(void *d,struct wl_registry *r,uint32_t name,const char *i,uint32_t v) {
 (void)d;
 if(!strcmp(i,"wl_compositor")) compositor=wl_registry_bind(r,name,&wl_compositor_interface,v<4?v:4);
 else if(!strcmp(i,"wl_shm")) shm=wl_registry_bind(r,name,&wl_shm_interface,1);
 else if(!strcmp(i,"xdg_wm_base")) {shell=wl_registry_bind(r,name,&xdg_wm_base_interface,1);xdg_wm_base_add_listener(shell,&shell_listener,NULL);}
 else if(!strcmp(i,"zwp_pointer_constraints_v1")) constraints=wl_registry_bind(r,name,&zwp_pointer_constraints_v1_interface,1);
 else if(!strcmp(i,"zwp_relative_pointer_manager_v1")) relative_manager=wl_registry_bind(r,name,&zwp_relative_pointer_manager_v1_interface,1);
 else if(!strcmp(i,"wl_seat")&&!pointer) {struct wl_seat *seat=wl_registry_bind(r,name,&wl_seat_interface,v<7?v:7);pointer=wl_seat_get_pointer(seat);wl_pointer_add_listener(pointer,&p_listener,NULL);keyboard=wl_seat_get_keyboard(seat);wl_keyboard_add_listener(keyboard,&k_listener,NULL);}
}
static void remove_global(void *d,struct wl_registry *r,uint32_t n) {(void)d;(void)r;(void)n;}
static const struct wl_registry_listener registry_listener={global,remove_global};
static void configure(void *d,struct xdg_surface *x,uint32_t serial) {(void)d;xdg_surface_ack_configure(x,serial);if(!configured){wl_surface_attach(surface,buffer,0,0);wl_surface_damage_buffer(surface,0,0,360,220);wl_surface_commit(surface);configured=1;}}
static const struct xdg_surface_listener x_listener={configure};
static void t_configure(void *d,struct xdg_toplevel *t,int32_t w,int32_t h,struct wl_array *a) {(void)d;(void)t;(void)w;(void)h;(void)a;}
static void t_close(void *d,struct xdg_toplevel *t) {(void)d;(void)t;running=0;}
static const struct xdg_toplevel_listener t_listener={.configure=t_configure,.close=t_close};
static void relock(void) {if(lock)zwp_locked_pointer_v1_destroy(lock);lock=zwp_pointer_constraints_v1_lock_pointer(constraints,surface,pointer,NULL,ZWP_POINTER_CONSTRAINTS_V1_LIFETIME_PERSISTENT);zwp_locked_pointer_v1_add_listener(lock,&lock_listener,NULL);}
int main(int argc,char **argv) {
 const char *runtime=getenv("XDG_RUNTIME_DIR"),*title=argc>1?argv[1]:"WAYLAND_RAW_SOURCE";
 if(!getenv("MOUSE_RELEASE_PRIVATE_FIXTURE")||!runtime||(strncmp(runtime,"/fixture/runtime-",17) && strncmp(runtime,"/fixture/r-",11)))return 2;
 display=wl_display_connect(NULL);if(!display)return 2;
 struct wl_registry *registry=wl_display_get_registry(display);wl_registry_add_listener(registry,&registry_listener,NULL);wl_display_roundtrip(display);
 if(!compositor||!shm||!shell||!pointer||!constraints||!relative_manager)return 2;
 struct zwp_relative_pointer_v1 *relative=zwp_relative_pointer_manager_v1_get_relative_pointer(relative_manager,pointer);zwp_relative_pointer_v1_add_listener(relative,&r_listener,NULL);
 int fd=memfd_create("wayland-private-frame",MFD_CLOEXEC);size_t bytes=360*220*4;ftruncate(fd,bytes);uint32_t *pixels=mmap(NULL,bytes,PROT_READ|PROT_WRITE,MAP_SHARED,fd,0);for(size_t i=0;i<bytes/4;i++)pixels[i]=0xff205080;
 struct wl_shm_pool *pool=wl_shm_create_pool(shm,fd,bytes);buffer=wl_shm_pool_create_buffer(pool,0,360,220,360*4,WL_SHM_FORMAT_XRGB8888);wl_shm_pool_destroy(pool);close(fd);
 surface=wl_compositor_create_surface(compositor);struct xdg_surface *x=xdg_wm_base_get_xdg_surface(shell,surface);xdg_surface_add_listener(x,&x_listener,NULL);struct xdg_toplevel *t=xdg_surface_get_toplevel(x);xdg_toplevel_add_listener(t,&t_listener,NULL);xdg_toplevel_set_title(t,title);xdg_toplevel_set_app_id(t,"wayland-raw-client");xdg_toplevel_set_min_size(t,360,220);xdg_toplevel_set_max_size(t,360,220);relock();wl_surface_commit(surface);while(!configured&&wl_display_dispatch(display)>=0){}
 puts("READY wayland-raw-client");fflush(stdout);
 while(running) {
  while(wl_display_prepare_read(display)!=0)if(wl_display_dispatch_pending(display)<0)goto done;
  wl_display_flush(display);struct pollfd fds[2]={{wl_display_get_fd(display),POLLIN,0},{STDIN_FILENO,POLLIN,0}};if(poll(fds,2,-1)<0){wl_display_cancel_read(display);break;}
  if(fds[0].revents&POLLIN){if(wl_display_read_events(display)<0)break;wl_display_dispatch_pending(display);}else wl_display_cancel_read(display);
  if(fds[1].revents&POLLIN) {char c[128];if(!fgets(c,sizeof(c),stdin))break;
   if(!strncmp(c,"stats",5))printf("STATS {\"title\":\"%s\",\"motion\":%lu,\"buttons\":%lu,\"button_ups\":%lu,\"raw\":%lu,\"enter\":%lu,\"leave\":%lu,\"focus_in\":%lu,\"focus_out\":%lu,\"locks\":%lu,\"unlocks\":%lu,\"relative\":%s}\n",title,motion,buttons,button_ups,raw,enters,leaves,focus_in,focus_out,locks,unlocks,active_lock?"true":"false");
   else if(!strncmp(c,"relock",6)){relock();puts("ACK relock");}
   else if(!strncmp(c,"unlock",6)){if(lock)zwp_locked_pointer_v1_destroy(lock);lock=NULL;active_lock=0;puts("ACK unlock");}
   else if(!strncmp(c,"quit",4))running=0;
   fflush(stdout);
  }
 }
 done:wl_display_disconnect(display);return 0;
}
