#!/bin/bash
# Flow OS 1.0 - builds a bootable, installable ISO (64-bit PC).
# Base: Debian 13 "trixie" with XFCE, a centred dock and animations.
# Run as root on Debian 13, or in a privileged debian:trixie container.
# The finished ISO appears in ./out
set -euo pipefail

[ "$(id -u)" -eq 0 ] || { echo "Run as root: sudo bash build.sh"; exit 1; }
. /etc/os-release
[ "${VERSION_CODENAME:-}" = "trixie" ] || { echo "This script needs Debian 13 (trixie)."; exit 1; }

OUT="$PWD/out"
WORK="$(mktemp -d /var/tmp/flowos.XXXXXX)"

export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y live-build ca-certificates gcc libc6-dev \
  libx11-dev libxrender-dev libxcomposite-dev libxdamage-dev libxfixes-dev

cd "$WORK"

lb config \
  --distribution trixie \
  --architecture amd64 \
  --archive-areas "main contrib non-free-firmware" \
  --binary-image iso-hybrid \
  --image-name flowos \
  --iso-volume "FLOWOS" \
  --iso-application "Flow OS" \
  --bootappend-live "boot=live components quiet splash hostname=flowos username=flow"

# ---- Apps that ship with Flow OS (add or remove lines) ----
cat > config/package-lists/flowos.list.chroot <<'EOF'
live-task-xfce
calamares
calamares-settings-debian
firmware-linux
firmware-iwlwifi
firmware-realtek
firmware-atheros
arc-theme
papirus-icon-theme
firefox-esr
vlc
gparted
timeshift
flatpak
git
curl
htop
fastfetch
plymouth
plymouth-themes
picom
plank
libxcomposite1
libxdamage1
libxrender1
libxfixes3
EOF

# ---- Original wallpaper ----
mkdir -p config/includes.chroot/usr/share/backgrounds/flowos
cat > config/includes.chroot/usr/share/backgrounds/flowos/flow.svg <<'EOF'
<svg xmlns="http://www.w3.org/2000/svg" width="1920" height="1080" viewBox="0 0 1920 1080">
  <defs>
    <linearGradient id="sky" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="#0b1026"/>
      <stop offset="1" stop-color="#123a5a"/>
    </linearGradient>
  </defs>
  <rect width="1920" height="1080" fill="url(#sky)"/>
  <path d="M0 720 C 420 560 760 900 1200 720 S 1720 560 1920 640 V1080 H0Z" fill="#1d6f8c" opacity="0.55"/>
  <path d="M0 830 C 380 720 820 990 1260 840 S 1740 760 1920 800 V1080 H0Z" fill="#27a9a0" opacity="0.45"/>
  <path d="M0 940 C 460 860 900 1060 1380 950 S 1780 900 1920 920 V1080 H0Z" fill="#6fe0c4" opacity="0.35"/>
</svg>
EOF

# ---- Default look (applied once, at first login) ----
mkdir -p config/includes.chroot/usr/local/bin config/includes.chroot/etc/xdg/autostart
cat > config/includes.chroot/usr/local/bin/flowos-look <<'EOF'
#!/bin/sh
done_file="$HOME/.config/flowos-look-done"
first_login() {
sleep 5
xfconf-query -c xsettings -p /Net/ThemeName -n -t string -s Arc-Dark
xfconf-query -c xsettings -p /Net/IconThemeName -n -t string -s Papirus-Dark
xfconf-query -c xfwm4 -p /general/theme -n -t string -s Arc-Dark
xfconf-query -c xfce4-desktop -l | grep '/last-image$' | while read -r key; do
  xfconf-query -c xfce4-desktop -p "$key" -s /usr/share/backgrounds/flowos/flow.svg
done
dock=net.launchpad.plank.dock.settings:/net/launchpad/plank/docks/dock1/
gsettings set "$dock" theme 'Transparent'
gsettings set "$dock" zoom-enabled true
gsettings set "$dock" zoom-percent 140
# keep only the top panel; the dock replaces the bottom one
xfconf-query -c xfce4-panel -p /panels --force-array -t int -s 1
xfce4-panel -r
mkdir -p "$HOME/.config" && touch "$done_file"
}
[ -e "$done_file" ] || first_login
# every login: flowcomp draws the animations; picom takes over if it fails
xfconf-query -c xfwm4 -p /general/use_compositing -n -t bool -s false
sleep 1
(flowcomp ||
 picom --config /etc/xdg/flowos-picom.conf --backend glx ||
 picom --config /etc/xdg/flowos-picom.conf --backend xrender) &
plank &
EOF
cat > config/includes.chroot/etc/xdg/autostart/flowos-look.desktop <<'EOF'
[Desktop Entry]
Type=Application
Name=Flow OS look
Exec=/usr/local/bin/flowos-look
OnlyShowIn=XFCE;
EOF

# ---- Animations, shadows and rounded corners ----
cat > config/includes.chroot/etc/xdg/flowos-picom.conf <<'EOF'
vsync = true;
shadow = true;
shadow-radius = 16;
shadow-offset-x = -14;
shadow-offset-y = -12;
shadow-opacity = 0.35;
corner-radius = 12;
animations = (
  { triggers = ["open", "show"]; preset = "appear"; duration = 0.25; },
  { triggers = ["close", "hide"]; preset = "disappear"; duration = 0.2; }
);
rules = (
  { match = "window_type = 'dock' || window_type = 'desktop'"; corner-radius = 0; shadow = false; }
);
EOF

# ---- flowcomp: the Flow OS compositor ----
mkdir -p config/includes.chroot/usr/local/bin
cat > flowcomp.c <<'FLOWCOMP_C'
/* flowcomp: the Flow OS compositor (experimental).
 * Fade + zoom when windows open and close, soft shadows.
 * Set FLOWCOMP_SLOW=5 to see the animations five times slower. */
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <X11/Xlib.h>
#include <X11/Xatom.h>
#include <X11/extensions/Xcomposite.h>
#include <X11/extensions/Xdamage.h>
#include <X11/extensions/Xfixes.h>
#include <X11/extensions/Xrender.h>

#define OPEN_MS 220.0
#define CLOSE_MS 170.0

typedef struct {
    Window id;
    int x, y, w, h, bw;
    int mapped, dead, argb, plain, input_only;
    int anim;          /* 0 none, 1 opening, -1 closing */
    double start;
    Visual *visual;
    Pixmap pix;
    Picture pic;
    Damage damage;
} Win;

static Display *dpy;
static Window root, overlay;
static Win *wins;              /* bottom of the stack first */
static int nwins, cap, sw, sh, dirty = 1;
static Picture screen_pic, back_pic;
static Pixmap back_pix;
static double slow = 1.0;
static Atom a_type, a_dock, a_desktop;

static double now_ms(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1000.0 + t.tv_nsec / 1e6;
}

/* Windows can vanish at any moment, so X errors are not fatal. */
static int ignore_error(Display *d, XErrorEvent *e) { (void)d; (void)e; return 0; }

static int find(Window id) {
    for (int i = 0; i < nwins; i++)
        if (wins[i].id == id && !wins[i].dead) return i;
    return -1;
}

static void drop_pixmap(Win *w) {
    if (w->pic) XRenderFreePicture(dpy, w->pic);
    if (w->pix) XFreePixmap(dpy, w->pix);
    w->pic = 0;
    w->pix = 0;
}

/* Docks and the desktop get no shadow or animation. The type is set on the
 * app window, which the window manager puts inside a frame. */
static int is_plain(Window id, int depth) {
    Atom type, *data = NULL;
    int format, plain = 0;
    unsigned long n, left;
    if (XGetWindowProperty(dpy, id, a_type, 0, 8, False, XA_ATOM, &type, &format,
                           &n, &left, (unsigned char **)&data) == Success && data) {
        for (unsigned long i = 0; i < n; i++)
            if (data[i] == a_dock || data[i] == a_desktop) plain = 1;
        XFree(data);
        if (n) return plain;
    }
    if (depth <= 0) return 0;
    Window r, p, *kids = NULL;
    unsigned int count;
    if (XQueryTree(dpy, id, &r, &p, &kids, &count) && kids) {
        for (unsigned int i = 0; i < count && !plain; i++)
            plain = is_plain(kids[i], depth - 1);
        XFree(kids);
    }
    return plain;
}

static void grab_pixmap(Win *w) {
    drop_pixmap(w);
    XRenderPictFormat *f = XRenderFindVisualFormat(dpy, w->visual);
    if (!f) return;
    XRenderPictureAttributes pa;
    pa.subwindow_mode = IncludeInferiors;
    w->pix = XCompositeNameWindowPixmap(dpy, w->id);
    w->pic = XRenderCreatePicture(dpy, w->pix, f, CPSubwindowMode, &pa);
    XRenderSetPictureFilter(dpy, w->pic, FilterBilinear, NULL, 0);
    w->argb = f->type == PictTypeDirect && f->direct.alphaMask;
}

static void add_window(Window id) {
    XWindowAttributes a;
    if (id == overlay || find(id) >= 0 || !XGetWindowAttributes(dpy, id, &a)) return;
    if (nwins == cap) {
        cap = cap ? cap * 2 : 64;
        wins = realloc(wins, cap * sizeof(Win));
        if (!wins) exit(1);
    }
    Win *w = &wins[nwins++];
    memset(w, 0, sizeof *w);
    w->id = id;
    w->x = a.x; w->y = a.y; w->w = a.width; w->h = a.height; w->bw = a.border_width;
    w->visual = a.visual;
    w->input_only = a.class == InputOnly;
    if (w->input_only) return;
    w->damage = XDamageCreate(dpy, id, XDamageReportNonEmpty);
    if (a.map_state == IsViewable) {
        w->mapped = 1;
        w->plain = is_plain(id, 2);
        grab_pixmap(w);
    }
}

static void remove_at(int i) {
    drop_pixmap(&wins[i]);
    memmove(&wins[i], &wins[i + 1], (nwins - i - 1) * sizeof(Win));
    nwins--;
}

/* Move window i so that it sits just above the sibling `above`. */
static void restack(int i, Window above) {
    Win w = wins[i];
    memmove(&wins[i], &wins[i + 1], (nwins - i - 1) * sizeof(Win));
    int to = 0;
    if (above != None) {
        to = nwins - 1;
        for (int j = 0; j < nwins - 1; j++)
            if (wins[j].id == above) { to = j + 1; break; }
    }
    memmove(&wins[to + 1], &wins[to], (nwins - 1 - to) * sizeof(Win));
    wins[to] = w;
}

static void gone(Window id) {
    int i = find(id);
    if (i < 0) return;
    Win *w = &wins[i];
    w->dead = 1;
    if (w->anim != -1) {
        if (w->mapped && w->pic && !w->plain) { w->anim = -1; w->start = now_ms(); }
        else remove_at(i);
    }
    dirty = 1;
}

static void make_buffer(void) {
    if (back_pic) XRenderFreePicture(dpy, back_pic);
    if (back_pix) XFreePixmap(dpy, back_pix);
    XRenderPictFormat *f = XRenderFindVisualFormat(dpy, DefaultVisual(dpy, DefaultScreen(dpy)));
    back_pix = XCreatePixmap(dpy, root, sw, sh, DefaultDepth(dpy, DefaultScreen(dpy)));
    back_pic = XRenderCreatePicture(dpy, back_pix, f, 0, NULL);
}

static void shadow(int x, int y, int w, int h, double alpha) {
    XRenderColor c = {0, 0, 0, (unsigned short)(alpha * 0.035 * 0xffff)};
    for (int i = 1; i <= 10; i++)
        XRenderFillRectangle(dpy, PictOpOver, back_pic, &c,
                             x - i, y - i + 4, w + 2 * i, h + 2 * i);
}

/* Draw every window; returns 1 while something is still animating. */
static int paint(void) {
    XRenderColor black = {0, 0, 0, 0xffff};
    XRenderFillRectangle(dpy, PictOpSrc, back_pic, &black, 0, 0, sw, sh);
    double t = now_ms();
    int busy = 0;
    for (int i = 0; i < nwins; i++) {
        Win *w = &wins[i];
        if (!w->pic || (!w->mapped && w->anim != -1)) continue;
        double alpha = 1.0, scale = 1.0;
        if (w->anim) {
            double p = (t - w->start) / ((w->anim > 0 ? OPEN_MS : CLOSE_MS) * slow);
            if (p >= 1.0) {
                if (w->anim < 0) {
                    w->anim = 0;
                    w->mapped = 0;
                    drop_pixmap(w);
                    if (w->dead) { remove_at(i); i--; }
                    continue;
                }
                w->anim = 0;
            } else {
                double e = 1.0 - (1.0 - p) * (1.0 - p) * (1.0 - p);
                if (w->anim > 0) { alpha = e; scale = 0.90 + 0.10 * e; }
                else { alpha = 1.0 - e; scale = 1.0 - 0.08 * e; }
                busy = 1;
            }
        }
        int fw = w->w + 2 * w->bw, fh = w->h + 2 * w->bw;
        int dw = (int)(fw * scale), dh = (int)(fh * scale);
        int dx = w->x + (fw - dw) / 2, dy = w->y + (fh - dh) / 2;
        if (!w->plain && !w->argb && (fw < sw || fh < sh)) shadow(dx, dy, dw, dh, alpha);

        XTransform xf = {{{XDoubleToFixed(1.0 / scale), 0, 0},
                          {0, XDoubleToFixed(1.0 / scale), 0},
                          {0, 0, XDoubleToFixed(1.0)}}};
        XRenderSetPictureTransform(dpy, w->pic, &xf);
        Picture mask = None;
        if (alpha < 1.0) {
            XRenderColor c = {0, 0, 0, (unsigned short)(alpha * 0xffff)};
            mask = XRenderCreateSolidFill(dpy, &c);
        }
        XRenderComposite(dpy, w->argb || mask ? PictOpOver : PictOpSrc, w->pic, mask,
                         back_pic, 0, 0, 0, 0, dx, dy, dw, dh);
        if (mask) XRenderFreePicture(dpy, mask);
    }
    XRenderComposite(dpy, PictOpSrc, back_pic, None, screen_pic, 0, 0, 0, 0, 0, 0, sw, sh);
    XFlush(dpy);
    return busy;
}

static void handle(XEvent *ev, int damage_event) {
    int i;
    if (ev->type == damage_event + XDamageNotify) {
        XDamageSubtract(dpy, ((XDamageNotifyEvent *)ev)->damage, None, None);
        dirty = 1;
        return;
    }
    switch (ev->type) {
    case CreateNotify:
        if (ev->xcreatewindow.parent == root) add_window(ev->xcreatewindow.window);
        break;
    case DestroyNotify:
        gone(ev->xdestroywindow.window);
        break;
    case ReparentNotify:
        if (ev->xreparent.parent == root) add_window(ev->xreparent.window);
        else if ((i = find(ev->xreparent.window)) >= 0) {
            if (wins[i].damage) XDamageDestroy(dpy, wins[i].damage);
            remove_at(i);
        }
        break;
    case MapNotify:
        if ((i = find(ev->xmap.window)) >= 0 && !wins[i].input_only) {
            Win *w = &wins[i];
            w->mapped = 1;
            w->plain = is_plain(w->id, 2);
            grab_pixmap(w);
            w->anim = w->plain ? 0 : 1;
            w->start = now_ms();
        }
        break;
    case UnmapNotify:
        if ((i = find(ev->xunmap.window)) >= 0 && wins[i].mapped) {
            Win *w = &wins[i];
            if (w->plain || !w->pic) { w->mapped = 0; w->anim = 0; drop_pixmap(w); }
            else { w->anim = -1; w->start = now_ms(); }
        }
        break;
    case ConfigureNotify: {
        XConfigureEvent *c = &ev->xconfigure;
        if (c->window == root) {
            sw = c->width; sh = c->height;
            make_buffer();
        } else if ((i = find(c->window)) >= 0) {
            Win *w = &wins[i];
            int resized = w->w != c->width || w->h != c->height || w->bw != c->border_width;
            w->x = c->x; w->y = c->y; w->w = c->width; w->h = c->height; w->bw = c->border_width;
            if (resized && w->mapped && w->anim != -1) grab_pixmap(w);
            restack(i, c->above);
        }
        break;
    }
    case CirculateNotify:
        if ((i = find(ev->xcirculate.window)) >= 0)
            restack(i, ev->xcirculate.place == PlaceOnTop ? wins[nwins - 1].id : None);
        break;
    default:
        return;
    }
    dirty = 1;
}

int main(void) {
    int ce, cerr, damage_event, derr, re, rerr, major = 0, minor = 3;
    if (!(dpy = XOpenDisplay(NULL))) { fputs("flowcomp: no display\n", stderr); return 1; }
    if (!XCompositeQueryExtension(dpy, &ce, &cerr) ||
        !XCompositeQueryVersion(dpy, &major, &minor) || (major == 0 && minor < 3) ||
        !XDamageQueryExtension(dpy, &damage_event, &derr) ||
        !XRenderQueryExtension(dpy, &re, &rerr)) {
        fputs("flowcomp: the X server lacks a needed extension\n", stderr);
        return 1;
    }
    XSetErrorHandler(ignore_error);
    int scr = DefaultScreen(dpy);
    root = RootWindow(dpy, scr);
    sw = DisplayWidth(dpy, scr);
    sh = DisplayHeight(dpy, scr);

    /* Only one compositor may run at a time. */
    char name[32];
    snprintf(name, sizeof name, "_NET_WM_CM_S%d", scr);
    Atom cm = XInternAtom(dpy, name, False);
    if (XGetSelectionOwner(dpy, cm) != None) {
        fputs("flowcomp: another compositor is running\n", stderr);
        return 1;
    }
    Window owner = XCreateSimpleWindow(dpy, root, -10, -10, 1, 1, 0, 0, 0);
    XSetSelectionOwner(dpy, cm, owner, CurrentTime);

    a_type = XInternAtom(dpy, "_NET_WM_WINDOW_TYPE", False);
    a_dock = XInternAtom(dpy, "_NET_WM_WINDOW_TYPE_DOCK", False);
    a_desktop = XInternAtom(dpy, "_NET_WM_WINDOW_TYPE_DESKTOP", False);
    const char *s = getenv("FLOWCOMP_SLOW");
    if (s && atof(s) > 0) slow = atof(s);

    XGrabServer(dpy);
    XCompositeRedirectSubwindows(dpy, root, CompositeRedirectManual);
    overlay = XCompositeGetOverlayWindow(dpy, root);
    /* Let clicks pass through the overlay to the windows below. */
    XserverRegion empty = XFixesCreateRegion(dpy, NULL, 0);
    XFixesSetWindowShapeRegion(dpy, overlay, 2 /* input shape */, 0, 0, empty);
    XFixesDestroyRegion(dpy, empty);

    XRenderPictureAttributes pa;
    pa.subwindow_mode = IncludeInferiors;
    screen_pic = XRenderCreatePicture(dpy, overlay,
        XRenderFindVisualFormat(dpy, DefaultVisual(dpy, scr)), CPSubwindowMode, &pa);
    make_buffer();

    XSelectInput(dpy, root, SubstructureNotifyMask | StructureNotifyMask);
    Window r, p, *kids = NULL;
    unsigned int count;
    if (XQueryTree(dpy, root, &r, &p, &kids, &count) && kids) {
        for (unsigned int i = 0; i < count; i++)
            if (kids[i] != owner) add_window(kids[i]);
        XFree(kids);
    }
    XUngrabServer(dpy);

    struct pollfd fd = {ConnectionNumber(dpy), POLLIN, 0};
    int busy = 0;
    double last = 0;
    for (;;) {
        while (XPending(dpy)) {
            XEvent ev;
            XNextEvent(dpy, &ev);
            handle(&ev, damage_event);
        }
        /* At most one frame every 16 ms; sleep when nothing changes. */
        double wait = last + 16 - now_ms();
        if ((dirty || busy) && wait <= 0) {
            dirty = 0;
            last = now_ms();
            busy = paint();
            continue;
        }
        poll(&fd, 1, (dirty || busy) ? (int)wait + 1 : -1);
    }
}
FLOWCOMP_C
gcc -O2 -Wall flowcomp.c -o config/includes.chroot/usr/local/bin/flowcomp \
  -lX11 -lXrender -lXcomposite -lXdamage -lXfixes

# ---- Name the system and apply the look ----
mkdir -p config/hooks/normal
cat > config/hooks/normal/0500-flowos.hook.chroot <<'EOF'
#!/bin/sh
set -e
sed -i 's/^PRETTY_NAME=.*/PRETTY_NAME="Flow OS 1.0"/' /usr/lib/os-release
chmod +x /usr/local/bin/flowos-look
# Animated boot screen
plymouth-set-default-theme -R spinfinity
EOF
chmod +x config/hooks/normal/0500-flowos.hook.chroot

lb build

mkdir -p "$OUT"
cp ./*.iso "$OUT/"
(cd "$OUT" && sha256sum ./*.iso > SHA256SUMS)
echo "Done. Your ISO is in $OUT"
