// ======================================================================
// Author : $Author$
// Version: $Revision: 1507 $
// Date   : $Date: 2018-08-13 08:17:53 -0400 (Mon, 13 Aug 2018) $
// Url    : $URL$
// ======================================================================

// ======================================================================
// Copyright: (C) 2008-2013 Gregor Cramer
// Modified for Chesswiz, 2026; see docs/UPSTREAM.md
// ======================================================================

// ======================================================================
// This program is free software; you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation; either version 2 of the License, or
// (at your option) any later version.
// ======================================================================

#include <stdlib.h>
#include "tk_init.h"

#include "u_base.h"

#include "m_stdio.h"
#include "m_types.h"
#include "m_assert.h"

#include <tcl.h>
#include <tk.h>

#include <string.h>
#include <ctype.h>


struct Rect
{
	Rect() :left(0), right(0), width(0), height(0) {}

	bool isEmpty() const { return height == 0 || width == 0 || left == 0 || right == 0; }
	bool hasSize() const { return height > 0 && width > 0; }

	void set(unsigned long const* data)
	{
		left		= data[0];
		right		= data[1];
		width		= data[2];
		height	= data[3];
	}

	int left;
	int right;
	int width;
	int height;
};

#if defined(_WIN32) || defined(__WIN32__)
# include <tkWinInt.h>
#endif

#ifdef __APPLE__
extern "C" void chesswizAquaGeometry(Tk_Window, int, int*);
extern "C" int chesswizAquaWorkAreas(Tk_Window, int*, int);
extern "C" double chesswizAquaDpi(Tk_Window);
#endif

#if defined(_WIN32) || defined(__WIN32__)
struct WorkAreaList
{
	enum { MaxMonitors = 32 };
	RECT areas[MaxMonitors];
	int count;
	int hostIndex;
	HMONITOR host;
};

static BOOL CALLBACK collectWorkArea(HMONITOR monitor, HDC, LPRECT, LPARAM data)
{
	WorkAreaList* list = reinterpret_cast<WorkAreaList*>(data);
	if (list->count >= WorkAreaList::MaxMonitors) return FALSE;
	MONITORINFO info = {};
	info.cbSize = sizeof(info);
	if (!GetMonitorInfo(monitor, &info)) return TRUE;
	if (monitor == list->host) list->hostIndex = list->count;
	list->areas[list->count++] = info.rcWork;
	return TRUE;
}
#endif

static Tcl_Command tk_cmd = 0;


//#define GET_EXTENTS_IMMEDIATELY


#if !defined(_WIN32) && !defined(__WIN32__) && !defined(__APPLE__)

# include <X11/Xlib.h>
# include <X11/Xutil.h>
# include <X11/Xatom.h>
# include <X11/Xresource.h>
# include <X11/extensions/Xrandr.h>
# include <X11/extensions/Xinerama.h>
# include "tk_monitor_geometry.h"


// MWM decorations values
# define MWM_DECOR_NONE				0
# define MWM_DECOR_ALL				(1L << 0)
# define MWM_DECOR_BORDER			(1L << 1)
# define MWM_DECOR_RESIZEH			(1L << 2)
# define MWM_DECOR_TITLE			(1L << 3)
# define MWM_DECOR_MENU				(1L << 4)
# define MWM_DECOR_MINIMIZE		(1L << 5)
# define MWM_DECOR_MAXIMIZE		(1L << 6)

# define MWM_FUNC_ALL				(1L << 0)
# define MWM_FUNC_RESIZE			(1L << 1)
# define MWM_FUNC_MOVE				(1L << 2)
# define MWM_FUNC_MINIMIZE			(1L << 3)
# define MWM_FUNC_MAXIMIZE			(1L << 4)
# define MWM_FUNC_CLOSE				(1L << 5)

# define MWM_HINTS_FUNCTIONS		(1L << 0)
# define MWM_HINTS_DECORATIONS	(1L << 1)


// KDE decoration values
enum
{
	KDE_noDecoration = 0,
	KDE_normalDecoration = 1,
	KDE_tinyDecoration = 2,
	KDE_noFocus = 256,
	KDE_standaloneMenuBar = 512,
	KDE_desktopIcon = 1024,
	KDE_staysOnTop = 2048
};

struct MWM_Hints
{
	unsigned long flags;
	unsigned long functions;
	unsigned long decorations;
	long input_mode;
	unsigned long status;
};

struct MyAtom
{
	MyAtom(char const* name) :m_name(name), m_atom(None), m_allocate(true) {}

	Atom get(Display* display, bool onlyIfExists)
	{
		if (m_allocate)
		{
			m_atom = XInternAtom(display, m_name, onlyIfExists ? True : False);
			// Do not cache a failed "only if exists" lookup: a window
			// manager or taskbar may intern _NET_WORKAREA after startup,
			// and a new strut must still be picked up so floating windows
			// can be re-clamped into the shrunken work area.
			if (m_atom != None || !onlyIfExists)
				m_allocate = false;
		}

		return m_atom;
	}

	char const*	m_name;
	Atom			m_atom;
	bool			m_allocate;
};


static char const* XA_KDE_NET_WM_FRAME_STRUT				= "_KDE_NET_WM_FRAME_STRUT";
static char const* XA_KDE_NET_WM_WINDOW_TYPE_OVERRIDE	= "_KDE_NET_WM_WINDOW_TYPE_OVERRIDE";
static char const* XA_KWM_WIN_DECORATION					= "KWM_WIN_DECORATION";
static char const* XA_MOTIF_WM_HINTS						= "_MOTIF_WM_HINTS";
static char const* XA_NET_ACTIVE_WINDOW					= "_NET_ACTIVE_WINDOW";
static char const* XA_NET_CURRENT_DESKTOP					= "_NET_CURRENT_DESKTOP";
static char const* XA_NET_FRAME_EXTENTS					= "_NET_FRAME_EXTENTS";
static char const* XA_NET_NUMBER_OF_DESKTOPS				= "_NET_NUMBER_OF_DESKTOPS";
static char const* XA_NET_REQUEST_FRAME_EXTENTS			= "_NET_REQUEST_FRAME_EXTENTS";
static char const* XA_NET_SUPPORTED							= "_NET_SUPPORTED";
static char const* XA_NET_WM_ACTION_CLOSE					= "_NET_WM_ACTION_CLOSE";
static char const* XA_NET_WM_ACTION_MAXIMIZE_HORZ		= "_NET_WM_ACTION_MAXIMIZE_HORZ";
static char const* XA_NET_WM_ACTION_MAXIMIZE_VERT		= "_NET_WM_ACTION_MAXIMIZE_VERT";
static char const* XA_NET_WM_ACTION_MOVE					= "_NET_WM_ACTION_MOVE";
static char const* XA_NET_WM_ACTION_RESIZE				= "_NET_WM_ACTION_RESIZE";
static char const* XA_NET_WM_ALLOWED_ACTIONS				= "_NET_WM_ALLOWED_ACTIONS";
static char const* XA_NET_WM_DESKTOP						= "_NET_WM_DESKTOP";
static char const* XA_NET_WM_WINDOW_TYPE					= "_NET_WM_WINDOW_TYPE";
static char const* XA_NET_WM_WINDOW_TYPE_DIALOG			= "_NET_WM_WINDOW_TYPE_DIALOG";
static char const* XA_NET_WM_WINDOW_TYPE_MENU			= "_NET_WM_WINDOW_TYPE_MENU";
static char const* XA_NET_WM_WINDOW_TYPE_NORMAL			= "_NET_WM_WINDOW_TYPE_NORMAL";
static char const* XA_NET_WM_WINDOW_TYPE_SPLASH			= "_NET_WM_WINDOW_TYPE_SPLASH";
static char const* XA_NET_WM_WINDOW_TYPE_TOOLBAR		= "_NET_WM_WINDOW_TYPE_TOOLBAR";
static char const* XA_NET_WORKAREA							= "_NET_WORKAREA";
static char const* XA_WIN_HINTS								= "_WIN_HINTS";
static char const* XA_WM_CLIENT_LEADER						= "WM_CLIENT_LEADER";

static MyAtom AtomList[] =
{
	XA_KDE_NET_WM_FRAME_STRUT,
	XA_KDE_NET_WM_WINDOW_TYPE_OVERRIDE,
	XA_KWM_WIN_DECORATION,
	XA_MOTIF_WM_HINTS,
	XA_NET_ACTIVE_WINDOW,
	XA_NET_CURRENT_DESKTOP,
	XA_NET_FRAME_EXTENTS,
	XA_NET_NUMBER_OF_DESKTOPS,
	XA_NET_REQUEST_FRAME_EXTENTS,
	XA_NET_SUPPORTED,
	XA_NET_WM_ACTION_CLOSE,
	XA_NET_WM_ACTION_MAXIMIZE_HORZ,
	XA_NET_WM_ACTION_MAXIMIZE_VERT,
	XA_NET_WM_ACTION_MOVE,
	XA_NET_WM_ACTION_RESIZE,
	XA_NET_WM_ALLOWED_ACTIONS,
	XA_NET_WM_DESKTOP,
	XA_NET_WM_WINDOW_TYPE,
	XA_NET_WM_WINDOW_TYPE_DIALOG,
	XA_NET_WM_WINDOW_TYPE_MENU,
	XA_NET_WM_WINDOW_TYPE_NORMAL,
	XA_NET_WM_WINDOW_TYPE_SPLASH,
	XA_NET_WM_WINDOW_TYPE_TOOLBAR,
	XA_NET_WORKAREA,
	XA_WIN_HINTS,
	XA_WM_CLIENT_LEADER,
};

static Rect m_extents;
#ifdef GET_EXTENTS_IMMEDIATELY
static bool m_timeout = false;
#endif


static unsigned char*
getProperty(Display* display, Window window, Atom atom, unsigned length, unsigned offset = 0)
{
	Atom				actualType;
	unsigned long	nitems;
	unsigned long	bytesAfter;
	int				actualFormat;
	unsigned char*	prop = 0;

	int status = XGetWindowProperty(	display,
												window,
												atom,
												offset,
												length,
												False,
												XA_CARDINAL,
												&actualType,
												&actualFormat,
												&nitems,
												&bytesAfter,
												&prop);

	if (status == Success && actualType == XA_CARDINAL && nitems >= length && actualFormat == 32)
		return prop; // The caller owns the accepted buffer.

	if (prop)
		XFree(prop);
	return 0;
}


static void
changeProperty1(Display* display, Window window, Atom which, void* data, int nelements)
{
	XChangeProperty(	display,
							window,
							which,
							which,
							32,
							PropModeReplace,
							static_cast<unsigned char*>(data),
							nelements);
}


static void
changeProperty2(Display* display, Window window, Atom prop, void* data, int nelements)
{
	XChangeProperty(	display,
							window,
							prop,
							XA_ATOM,
							32,
							PropModeReplace,
							static_cast<unsigned char*>(data),
							nelements);
}


static int
checkAtom(Atom& request, Display* display, char const* name)
{
	for (unsigned i = 0; i < U_NUMBER_OF(AtomList); ++i)
	{
		if (AtomList[i].m_name == name)
		{
			request = AtomList[i].get(display, true);
			return request != None;
		}
	}

	return 0;
}


static Atom
getAtom(Display* display, char const* name)
{
	for (unsigned i = 0; i < U_NUMBER_OF(AtomList); ++i)
	{
		if (AtomList[i].m_name == name)
			return AtomList[i].get(display, false);
	}

	return None;
}


static int
changeDecoration(Tk_Window tkwin, Window window, char const* property)
{
	M_ASSERT(property);

	Atom	request;
	int	rc = 0;

	Display* display = Tk_Display(tkwin);

	XLockDisplay(display);

	// First try to set MWM hints (works!)
	if ((rc = checkAtom(request, display, XA_MOTIF_WM_HINTS)))
	{
		MWM_Hints hints = { MWM_HINTS_DECORATIONS, 0, MWM_DECOR_NONE, 0, 0 };
		changeProperty1(display, window, request, &hints, sizeof(hints)/sizeof(unsigned long));
	}

	// Now try to set KWM hints (doesn't work for any reason)
	if ((rc = checkAtom(request, display, XA_KWM_WIN_DECORATION)))
	{
		unsigned long KWMHints = KDE_tinyDecoration;
		changeProperty1(display, window, request, &KWMHints, 1);
	}

	// Now try to set GNOME hints (working?)
	if ((rc = checkAtom(request, display, XA_WIN_HINTS)))
	{
		unsigned long GNOMEHints = 0;
		changeProperty1(display, window, request, &GNOMEHints, 1);
	}

	// Now try to set KDE NET_WM hints
	if ((rc = checkAtom(request, display, XA_KDE_NET_WM_WINDOW_TYPE_OVERRIDE)))
	{
		Atom netWmHints[2] =
		{
			request,
			Tk_InternAtom(tkwin, property),
		};
		changeProperty2(display, window, request, &netWmHints, U_NUMBER_OF(netWmHints));
	}

	XUnlockDisplay(display);
	return rc;
}


static Window
getParent(Display* display, Window window)
{
	Window	root;
	Window	parent;
	Window*	childs;
	unsigned	nchilds;

	if (XQueryTree(display, window, &root, &parent, &childs, &nchilds) == 0)
		return window;

	if (childs)
		XFree(childs);

	if (parent == XDefaultRootWindow(display))
		return window;
	
	return parent;
}


void
setClientLeader(Tk_Window tkwin, Window window)
{
	static Window leader = 0;

	Atom		clientLeader	= Tk_InternAtom(tkwin, XA_WM_CLIENT_LEADER);
	Display*	display			= Tk_Display(tkwin);

	if (leader == 0)
	{
		Window rootWindow = XRootWindow(display, Tk_ScreenNumber(tkwin));
		leader = XCreateSimpleWindow(display, rootWindow, 0, 0, 1, 1, 0, 0, 0);
	}

	changeProperty1(display, getParent(display, window), clientLeader, &leader, 1);
}


void
raiseWindow(Tk_Window tkwin)
{
	Atom		atom				= Tk_InternAtom(tkwin, XA_NET_ACTIVE_WINDOW);
	Display*	display			= Tk_Display(tkwin);
	Window	rootWindow		= XRootWindow(display, Tk_ScreenNumber(tkwin));
	Window	activeWindow	= rootWindow;
	Window	window			= Tk_WindowId(tkwin);
	XEvent	xev;

	// NOTE: this function is not working although it should (seems to be a KDE problem)

	if (1)
	{
		Atom retAtom = None;
		int actualFormatReturn = 0;
		unsigned long nitemsReturn = 0;
		unsigned long bytesAfterReturn = 0;
		unsigned char *data = nullptr;

		if (XGetWindowProperty(
			display,
			rootWindow,
			atom,
			0, 1024,
			False,
			XA_WINDOW,
			&retAtom,
			&actualFormatReturn,
			&nitemsReturn,
			&bytesAfterReturn,
			&data) == Success && data)
		{
			if (nitemsReturn >= 1 && actualFormatReturn == 32)
				activeWindow = *((Window *)data);
			XFree(data);
		}
	}

	::memset(&xev, 0, sizeof(xev));
	xev.xclient.type = ClientMessage;
//	xev.xclient.send_event = True;
	xev.xclient.display = display;
	xev.xclient.window = window;
	xev.xclient.message_type = atom;
	xev.xclient.format = 32;
	xev.xclient.data.l[0] = 1;
	xev.xclient.data.l[1] = CurrentTime;
	xev.xclient.data.l[2] = activeWindow;

	XSendEvent(	display,
					rootWindow,
					False,
					SubstructureRedirectMask|SubstructureNotifyMask,
					&xev);
	XSync(display, False);

	Window w = Tk_IsTopLevel(tkwin) ? getParent(display, window) : window;
	XRaiseWindow(display, w);

	XSetInputFocus(display, window, RevertToParent, CurrentTime);
	XFlush(display);
}


#if 0
static void
setDesktop(Tk_Window tkwin, int desktop)
{
	if (desktop < 0)
		return;

	Display*	display	= Tk_Display(tkwin);
	Window	window	= Tk_WindowId(tkwin);
	Atom		request;

	if (!checkAtom(request, display, XA_NET_WM_DESKTOP))
		return;

	XWindowAttributes attr;
	XGetWindowAttributes(display, window, &attr);

	XEvent xev;
	memset(&xev, 0, sizeof(xev));

	xev.type = ClientMessage;
	xev.xclient.display = display;
	xev.xclient.window = window;
	xev.xclient.message_type = request;
	xev.xclient.format = 32;
	xev.xclient.data.l[0] = desktop;
	xev.xclient.data.l[1] = 1;

	XSendEvent(	display,
					attr.screen->root,
					False,
					SubstructureNotifyMask | SubstructureRedirectMask,
					&xev);
}
#endif


static int
getDesktop(Tk_Window tkwin)
{
	Display*	display	= Tk_Display(tkwin);
	Window	window	= getParent(display, Tk_WindowId(tkwin));
	Atom		request;

	if (!checkAtom(request, display, XA_NET_WM_DESKTOP))
		return -1;

	while (!Tk_IsTopLevel(tkwin))
	{
		if ((tkwin = Tk_Parent(tkwin)) == 0)
			return -1;
	}

	unsigned long* data = reinterpret_cast<unsigned long*>(getProperty(display, window, request, 1));

	if (data == 0)
		return -1;

	int desktop = *data;
	XFree(data);
	return desktop;
}


static void
setCurrentDesktop(Tk_Window tkwin, int desktop)
{
	if (desktop < 0)
		return;

	Display*	display	= Tk_Display(tkwin);
	Window	root		= XDefaultRootWindow(display);
	Atom		request;

	if (!checkAtom(request, display, XA_NET_CURRENT_DESKTOP))
		return;

	XEvent xev;
	memset(&xev, 0, sizeof(xev));

	xev.type = ClientMessage;
	xev.xclient.display = display;
	xev.xclient.window = root;
	xev.xclient.message_type = request;
	xev.xclient.format = 32;
	xev.xclient.data.l[0] = desktop;
	xev.xclient.data.l[1] = CurrentTime;

	XSendEvent(display, root, False, SubstructureNotifyMask | SubstructureRedirectMask, &xev);
}


static bool
getDesktopWorkArea(Display* display, Window root, int desktop, Rect& result)
{
	if (desktop < 0)
		return false;

	Atom		prop;

	if (!checkAtom(prop, display, XA_NET_WORKAREA))
		return false;

	unsigned long* data =
		reinterpret_cast<unsigned long*>(getProperty(display, root, prop, 4, 4*desktop));

	if (data == 0)
		return false;

	result.set(data);
	XFree(data);

	return true;
}


static int
getCurrentDesktop(Display* display)
{
	Window	root = XDefaultRootWindow(display);
	Atom		prop;

	if (!checkAtom(prop, display, XA_NET_CURRENT_DESKTOP))
		return -1;

	unsigned long* data = reinterpret_cast<unsigned long*>(getProperty(display, root, prop, 1));

	if (data == 0)
		return -1;

	int desktop = *data;
	XFree(data);

	return desktop;
}


static monitor_geometry::Rectangle
getMonitor(Tk_Window tkwin)
{
	using namespace monitor_geometry;
	Display* display = Tk_Display(tkwin);
	Window root = RootWindowOfScreen(Tk_Screen(tkwin));
	while (!Tk_IsTopLevel(tkwin) && Tk_Parent(tkwin)) tkwin = Tk_Parent(tkwin);
	int x, y;
	Tk_GetRootCoords(tkwin, &x, &y);
	x += Tk_Width(tkwin)/2;
	y += Tk_Height(tkwin)/2;
	Rectangle best(0, 0, WidthOfScreen(Tk_Screen(tkwin)), HeightOfScreen(Tk_Screen(tkwin)));
	long long nearest = -1;
	int event, error, major = 1, minor = 5, count = 0;
	if (XRRQueryExtension(display, &event, &error)
		&& XRRQueryVersion(display, &major, &minor)
		&& (major > 1 || (major == 1 && minor >= 5)))
	{
		XRRMonitorInfo* monitors = XRRGetMonitors(display, root, True, &count);
		for (int i = 0; monitors && i < count; ++i)
		{
			Rectangle r(monitors[i].x, monitors[i].y, monitors[i].width, monitors[i].height);
			if (r.width <= 0 || r.height <= 0) continue;
			long long d = distance(r, x, y);
			if (nearest < 0 || d < nearest) { nearest = d; best = r; }
		}
		if (monitors) XRRFreeMonitors(monitors);
	}
	if (nearest < 0 && XineramaIsActive(display))
	{
		XineramaScreenInfo* screens = XineramaQueryScreens(display, &count);
		for (int i = 0; screens && i < count; ++i)
		{
			Rectangle r(screens[i].x_org, screens[i].y_org, screens[i].width, screens[i].height);
			if (r.width <= 0 || r.height <= 0) continue;
			long long d = distance(r, x, y);
			if (nearest < 0 || d < nearest) { nearest = d; best = r; }
		}
		if (screens) XFree(screens);
	}
	return best;
}


static void
getWorkArea(Tk_Window tkwin, Rect& result)
{
	using namespace monitor_geometry;
	Display* display = Tk_Display(tkwin);
	Window root = RootWindowOfScreen(Tk_Screen(tkwin));
	Rect desktop;
	if (!getDesktopWorkArea(display, root, getDesktop(tkwin), desktop)
		&& !getDesktopWorkArea(display, root, getCurrentDesktop(display), desktop))
	{
		desktop.width = WidthOfScreen(Tk_Screen(tkwin));
		desktop.height = HeightOfScreen(Tk_Screen(tkwin));
	}
	Rectangle r = intersect(getMonitor(tkwin),
		Rectangle(desktop.left, desktop.right, desktop.width, desktop.height));
	result.left = r.x; result.right = r.y;
	result.width = r.width; result.height = r.height;
}


static bool
getDefaultExtents(Rect& result)
{
	result.left = 3;
	result.right = 3;
	result.width = 16;
	result.height = 6;

	return false;
}


#ifdef GET_EXTENTS_IMMEDIATELY
static void
timeoutProc(ClientData clientData)
{
	m_timeout = true;
}
#endif


static int
handleDesktopProperties(ClientData clientData, XEvent* xev)
{
	if (	xev->type == PropertyNotify
		&& xev->xproperty.atom == Atom(clientData)
		&& xev->xproperty.state == PropertyNewValue)
	{
		Atom extents;

		if (checkAtom(extents, xev->xany.display, XA_NET_FRAME_EXTENTS))
		{
			unsigned long* data = reinterpret_cast<unsigned long*>
											(getProperty(xev->xany.display, xev->xany.window, extents, 4));

			if (data)
			{
				m_extents.set(data);
				XFree(data);
			}
		}

#ifdef GET_EXTENTS_IMMEDIATELY
		m_timeout = true;
#endif
	}

	return 0;
}


static void
requestDesktopProperties(Tcl_Interp* ti, Tk_Window tkwin)
{
	// TODO: see gdkdisplay-x11.c

	Display*	display	= Tk_Display(tkwin);
	Window	window	= Tk_WindowId(tkwin);
	Atom		extents;

	if (checkAtom(extents, display, XA_NET_FRAME_EXTENTS))
	{
		Atom xaAtom = getAtom(display, XA_NET_REQUEST_FRAME_EXTENTS);

		XEvent xev;
		memset(&xev, 0, sizeof(xev));
		xev.xclient.message_type = xaAtom;
		xev.xclient.type = ClientMessage;
		xev.xclient.display = display;
		xev.xclient.window = window; // XXX is this the correct window?
		xev.xclient.format = 32;

		Window root = XDefaultRootWindow(display);
		XSendEvent(display, root, False, SubstructureRedirectMask | SubstructureNotifyMask, &xev);

#ifdef GET_EXTENTS_IMMEDIATELY
		Tk_CreateGenericHandler(handleDesktopProperties, ClientData(extents));
		Tcl_TimerToken timer = Tcl_CreateTimerHandler(250, timeoutProc, ti);

		m_timeout = false;

		while (!m_timeout)
			Tcl_DoOneEvent(TCL_ALL_EVENTS);

		Tcl_DeleteTimerHandler(timer);
		Tk_DeleteGenericHandler(handleDesktopProperties, ClientData(extents));
#else
		static Atom registeredExtents = None;
		if (registeredExtents != extents)
		{
			if (registeredExtents != None)
				Tk_DeleteGenericHandler(handleDesktopProperties, ClientData(registeredExtents));
			Tk_CreateGenericHandler(handleDesktopProperties, ClientData(extents));
			registeredExtents = extents;
		}
#endif
	}
}

#endif


static int
tcl_error(Tcl_Interp* ti, char const* fmt, ...)
{
	static char buf[512];
	static char extfmt[256];

	snprintf(extfmt, sizeof(extfmt), "%s: %s", Tcl_GetCommandName(ti, tk_cmd), fmt);

	va_list args;
	va_start(args, fmt);
	vsnprintf(buf, sizeof(buf), extfmt, args);
	va_end(args);

	Tcl_SetResult(ti, buf, TCL_STATIC);
	return TCL_ERROR;
}


static void
setResult(Tcl_Interp* ti, Rect& rect)
{
	Tcl_Obj* objs[4] =
	{
		Tcl_NewIntObj(rect.left),
		Tcl_NewIntObj(rect.right),
		Tcl_NewIntObj(rect.width),
		Tcl_NewIntObj(rect.height)
	};
	Tcl_SetObjResult(ti, Tcl_NewListObj(4, objs));
}


static int
cmdWM(ClientData, Tcl_Interp *ti, int objc, Tcl_Obj* const objv[])
{
	char const* Usage =	"Usage: ::scidb::tk::wm (frameless | splash | toolbar | menu | grid "
								"| setLeader | map | raise | sync | desktop | ondesktop | workarea | workareas | monitor | dpi) <window> ...";

	if (objc < 2)
		return tcl_error(ti, Usage);

	char const*	subcmd	= Tcl_GetString(objv[1]);
	char const*	path		= objc <= 2 ? 0 : Tcl_GetString(objv[2]);
	Tk_Window	tkmain	= Tk_MainWindow(ti);
	Tk_Window	tkwin		= path ? Tk_NameToWindow(ti, path, tkmain) : tkmain;

	if (!tkwin)
		return TCL_ERROR;
	
	if (path == 0)
		path = Tk_PathName(tkwin);

	int rc = 1;

	if (strcasecmp(subcmd, "grid") == 0)
	{
		char const* Usage =	"Usage: ::scidb::tk::wm grid <window> <baseWidth> "
									"<baseHeight> <widthInc> <heightInc>";

		if (objc != 7)
			return tcl_error(ti, Usage);

		int baseWidth, baseHeight, widthIncr, heightIncr;

		if (	Tcl_GetIntFromObj(ti, objv[3], &baseWidth ) != TCL_OK
			|| Tcl_GetIntFromObj(ti, objv[4], &baseHeight) != TCL_OK
			|| Tcl_GetIntFromObj(ti, objv[5], &widthIncr ) != TCL_OK
			|| Tcl_GetIntFromObj(ti, objv[6], &heightIncr) != TCL_OK)
		{
			return tcl_error(ti, Usage);
		}

		Tk_SetGrid(tkwin, baseWidth, baseHeight, widthIncr, heightIncr);
	}
	else if (strcasecmp(subcmd, "startup") == 0)
	{
#if !defined(_WIN32) && !defined(__WIN32__) && !defined(__APPLE__)
		getDefaultExtents(m_extents);
		requestDesktopProperties(ti, tkwin);
#endif
	}
	else if (strcasecmp(subcmd, "desktop") == 0)
	{
#if !defined(_WIN32) && !defined(__WIN32__) && !defined(__APPLE__)
		setCurrentDesktop(tkmain, getDesktop(tkwin));
#endif
	}
	else if (strcasecmp(subcmd, "ondesktop") == 0)
	{
		bool result = true;

#if !defined(_WIN32) && !defined(__WIN32__) && !defined(__APPLE__)
		int desktop1 = getCurrentDesktop(Tk_Display(tkwin));
		int desktop2 = getDesktop(tkwin);

		result = desktop1 >= 0 && desktop2 >= 0 && desktop1 == desktop2;
#endif

		Tcl_SetObjResult(ti, Tcl_NewBooleanObj(result));
		return TCL_OK;
	}
	else if (strcasecmp(subcmd, "dpi") == 0)
	{
		double dpi = 0.0;
#if defined(_WIN32) || defined(__WIN32__)
		Tk_MakeWindowExist(tkwin);
		HWND hwnd = TkWinGetHWND(Tk_WindowId(tkwin));
		// Resolve dynamically so older Windows versions still start.
		typedef UINT (WINAPI *WindowDpi)(HWND);
		WindowDpi query = reinterpret_cast<WindowDpi>(
			GetProcAddress(GetModuleHandleA("user32.dll"), "GetDpiForWindow"));
		if (query) dpi = query(hwnd);
		if (dpi <= 0.0)
		{
			HDC dc = GetDC(hwnd);
			if (dc) { dpi = GetDeviceCaps(dc, LOGPIXELSX); ReleaseDC(hwnd, dc); }
		}
#elif defined(__APPLE__)
		dpi = chesswizAquaDpi(tkwin);
#else
		Display* display = Tk_Display(tkwin);
		Window root = RootWindowOfScreen(Tk_Screen(tkwin));
		// XResourceManagerString is cached when XOpenDisplay runs. Read its
		// server property afresh so xrdb/desktop-settings changes are visible.
		Atom type; int format; unsigned long count, remaining;
		unsigned char* data = 0;
		if (XGetWindowProperty(display, root, XA_RESOURCE_MANAGER, 0, 65536,
			False, XA_STRING, &type, &format, &count, &remaining, &data) == Success
			&& type == XA_STRING && format == 8 && data)
		{
			XrmInitialize();
			XrmDatabase db = XrmGetStringDatabase(reinterpret_cast<char*>(data));
			char* resourceType = 0; XrmValue value;
			if (db && XrmGetResource(db, "Xft.dpi", "Xft.Dpi", &resourceType, &value))
			{
				char* end = 0;
				double candidate = strtod(value.addr, &end);
				if (end != value.addr && candidate > 0.0 && candidate < 10000.0) dpi = candidate;
			}
			if (db) XrmDestroyDatabase(db);
		}
		if (data) XFree(data);
		if (dpi <= 0.0)
		{
			monitor_geometry::Rectangle selected = getMonitor(tkwin);
			int event, error, major = 1, minor = 5, n = 0;
			if (XRRQueryExtension(display, &event, &error)
				&& XRRQueryVersion(display, &major, &minor)
				&& (major > 1 || (major == 1 && minor >= 5)))
			{
				XRRMonitorInfo* monitors = XRRGetMonitors(display, root, True, &n);
				for (int i = 0; monitors && i < n; ++i)
				{
					XRRMonitorInfo const& m = monitors[i];
					if (m.x == selected.x && m.y == selected.y && m.width == selected.width
						&& m.height == selected.height && m.mwidth > 0)
					{
						dpi = m.width * 25.4 / m.mwidth;
						break;
					}
				}
				if (monitors) XRRFreeMonitors(monitors);
			}
		}
		if (dpi <= 0.0)
		{
			// Older RandR servers expose only whole-screen physical sizes.
			// Do not use WidthMMOfScreen: Tk's scaling setter mutates that
			// client-side cache, which would feed user scaling back as OS DPI.
			int event, error;
			if (XRRQueryExtension(display, &event, &error))
			{
				XRRScreenConfiguration* config = XRRGetScreenInfo(display, root);
				if (config)
				{
					Rotation rotation; int n = 0;
					SizeID current = XRRConfigCurrentConfiguration(config, &rotation);
					XRRScreenSize* sizes = XRRConfigSizes(config, &n);
					if (sizes && current < n && sizes[current].mwidth > 0)
						dpi = sizes[current].width * 25.4 / sizes[current].mwidth;
					XRRFreeScreenConfigInfo(config);
				}
			}
		}
#endif
		Tcl_SetObjResult(ti, Tcl_NewDoubleObj(dpi));
		return TCL_OK;
	}
	else if (strcasecmp(subcmd, "workareas") == 0)
	{
		// Every monitor's work area, the monitor hosting <window> first: a
		// dialog may leave the main window only onto free desktop space, and
		// only crosses to another monitor when its own has none (VAL-DLG-026).
		Tcl_Obj* list = Tcl_NewListObj(0, 0);
		Tcl_IncrRefCount(list);

#if defined(_WIN32) || defined(__WIN32__)
		Tk_MakeWindowExist(tkwin);
		WorkAreaList monitors = {};
		monitors.hostIndex = -1;
		monitors.host = MonitorFromWindow(TkWinGetHWND(Tk_WindowId(tkwin)),
			MONITOR_DEFAULTTONEAREST);
		EnumDisplayMonitors(0, 0, collectWorkArea, reinterpret_cast<LPARAM>(&monitors));
		if (monitors.hostIndex < 0)
		{
			MONITORINFO info = {};
			info.cbSize = sizeof(info);
			if (GetMonitorInfo(monitors.host, &info)
				&& monitors.count < WorkAreaList::MaxMonitors)
			{
				monitors.hostIndex = monitors.count;
				monitors.areas[monitors.count++] = info.rcWork;
			}
		}
		// Two passes: the hosting monitor first, then the others.
		for (int pass = 0; pass < 2; ++pass)
		{
			for (int i = 0; i < monitors.count; ++i)
			{
				if ((pass == 0) != (i == monitors.hostIndex)) continue;
				RECT const& r = monitors.areas[i];
				Tcl_Obj* objs[4] =
				{
					Tcl_NewIntObj(r.left), Tcl_NewIntObj(r.top),
					Tcl_NewIntObj(r.right - r.left),
					Tcl_NewIntObj(r.bottom - r.top)
				};
				Tcl_ListObjAppendElement(ti, list, Tcl_NewListObj(4, objs));
			}
		}
#elif defined(__APPLE__)
		int geometry[4 * 32] = {};
		int count = chesswizAquaWorkAreas(tkwin, geometry, 32);
		for (int i = 0; i < count; ++i)
		{
			Tcl_Obj* objs[4] =
			{
				Tcl_NewIntObj(geometry[i * 4 + 0]),
				Tcl_NewIntObj(geometry[i * 4 + 1]),
				Tcl_NewIntObj(geometry[i * 4 + 2]),
				Tcl_NewIntObj(geometry[i * 4 + 3])
			};
			Tcl_ListObjAppendElement(ti, list, Tcl_NewListObj(4, objs));
		}
#else
		using namespace monitor_geometry;
		Display* display = Tk_Display(tkwin);
		Window root = RootWindowOfScreen(Tk_Screen(tkwin));
		Rect desktop;
		if (!getDesktopWorkArea(display, root, getDesktop(tkwin), desktop)
			&& !getDesktopWorkArea(display, root, getCurrentDesktop(display), desktop))
		{
			desktop.left = 0;
			desktop.right = 0;
			desktop.width = WidthOfScreen(Tk_Screen(tkwin));
			desktop.height = HeightOfScreen(Tk_Screen(tkwin));
		}
		Rectangle free(desktop.left, desktop.right, desktop.width, desktop.height);
		Rectangle containing = getMonitor(tkwin);
		int event, error, major = 1, minor = 5, count = 0;
		XRRMonitorInfo* monitors = 0;
		if (XRRQueryExtension(display, &event, &error)
			&& XRRQueryVersion(display, &major, &minor)
			&& (major > 1 || (major == 1 && minor >= 5)))
		{
			monitors = XRRGetMonitors(display, root, True, &count);
		}
		int match = -1;
		for (int i = 0; monitors && i < count; ++i)
		{
			if (monitors[i].x == containing.x && monitors[i].y == containing.y
				&& monitors[i].width == containing.width
				&& monitors[i].height == containing.height) { match = i; break; }
		}
		// Two passes: the main window's monitor first, then the others.
		for (int pass = 0; pass < 2 && monitors; ++pass)
		{
			for (int i = 0; i < count; ++i)
			{
				if ((pass == 0) != (i == match)) continue;
				Rectangle r = intersect(Rectangle(monitors[i].x, monitors[i].y,
					monitors[i].width, monitors[i].height), free);
				if (r.width <= 0 || r.height <= 0) continue;
				Tcl_Obj* objs[4] =
				{
					Tcl_NewIntObj(r.x), Tcl_NewIntObj(r.y),
					Tcl_NewIntObj(r.width), Tcl_NewIntObj(r.height)
				};
				Tcl_ListObjAppendElement(ti, list, Tcl_NewListObj(4, objs));
			}
		}
		if (monitors) XRRFreeMonitors(monitors);
		int have = 0;
		Tcl_ListObjLength(0, list, &have);
		if (have == 0 && XineramaIsActive(display))
		{
			XineramaScreenInfo* screens = XineramaQueryScreens(display, &count);
			for (int i = 0; screens && i < count; ++i)
			{
				Rectangle r = intersect(Rectangle(screens[i].x_org, screens[i].y_org,
					screens[i].width, screens[i].height), free);
				if (r.width <= 0 || r.height <= 0) continue;
				Tcl_Obj* objs[4] =
				{
					Tcl_NewIntObj(r.x), Tcl_NewIntObj(r.y),
					Tcl_NewIntObj(r.width), Tcl_NewIntObj(r.height)
				};
				Tcl_ListObjAppendElement(ti, list, Tcl_NewListObj(4, objs));
			}
			if (screens) XFree(screens);
		}
		Tcl_ListObjLength(0, list, &have);
		if (have == 0)
		{
			Tcl_Obj* objs[4] =
			{
				Tcl_NewIntObj(free.x), Tcl_NewIntObj(free.y),
				Tcl_NewIntObj(free.width), Tcl_NewIntObj(free.height)
			};
			Tcl_ListObjAppendElement(ti, list, Tcl_NewListObj(4, objs));
		}
#endif

		Tcl_SetObjResult(ti, list);
		Tcl_DecrRefCount(list);
		return TCL_OK;
	}
	else if (strcasecmp(subcmd, "workarea") == 0 || strcasecmp(subcmd, "monitor") == 0)
	{
		Rect result;

#if defined(_WIN32) || defined(__WIN32__)
		Tk_MakeWindowExist(tkwin);
		MONITORINFO info = {};
		info.cbSize = sizeof(info);
		if (GetMonitorInfo(MonitorFromWindow(TkWinGetHWND(Tk_WindowId(tkwin)),
							MONITOR_DEFAULTTONEAREST), &info))
		{
			result.left = info.rcWork.left;
			result.right = info.rcWork.top;
			result.width = info.rcWork.right - info.rcWork.left;
			result.height = info.rcWork.bottom - info.rcWork.top;
		}
#elif defined(__APPLE__)
		int geometry[4] = {};
		chesswizAquaGeometry(tkwin, 1, geometry);
		result.left = geometry[0]; result.right = geometry[1];
		result.width = geometry[2]; result.height = geometry[3];
#else
		if (strcasecmp(subcmd, "monitor") == 0)
		{
			monitor_geometry::Rectangle r = getMonitor(tkwin);
			result.left = r.x; result.right = r.y;
			result.width = r.width; result.height = r.height;
		}
		else getWorkArea(tkwin, result);
#endif

		if (result.hasSize())
			setResult(ti, result);

		return TCL_OK;
	}
	else if (strcasecmp(subcmd, "frame") == 0 || strcasecmp(subcmd, "frameextents") == 0)
	{
#if !defined(_WIN32) && !defined(__WIN32__) && !defined(__APPLE__)
		// Walk from Tk's client through its wrapper to the WM frame. Unlike
		// the global default extents, this measures this window's decorations.
		Display* display = Tk_Display(tkwin);
		Window current = Tk_WindowId(tkwin);
		for (int depth = 0; current != None && depth < 8; ++depth)
		{
			Window root, parent, *children = 0;
			unsigned count = 0;
			if (!XQueryTree(display, current, &root, &parent, &children, &count)) break;
			if (children) XFree(children);
			if (parent == root)
			{
				XWindowAttributes attrs;
				Window child;
				Rect frame;
				if (XGetWindowAttributes(display, current, &attrs)
					&& attrs.map_state == IsViewable
					&& XTranslateCoordinates(display, current, root, 0, 0,
						&frame.left, &frame.right, &child))
				{
					frame.width = attrs.width;
					frame.height = attrs.height;
					if (strcasecmp(subcmd, "frameextents") == 0)
					{
						XWindowAttributes client;
						int x, y;
						if (!XGetWindowAttributes(display, Tk_WindowId(tkwin), &client)
							|| !XTranslateCoordinates(display, Tk_WindowId(tkwin), root,
								0, 0, &x, &y, &child)) break;
						int left = x - frame.left, top = y - frame.right;
						frame.left = left;
						frame.right = attrs.width - client.width - left;
						frame.width = top;
						frame.height = attrs.height - client.height - top;
					}
					setResult(ti, frame);
				}
				break;
			}
			current = parent;
		}
#endif
		return TCL_OK;
	}
	else if (strcasecmp(subcmd, "extents") == 0)
	{
		Rect result;

#if defined(_WIN32) || defined(__WIN32__)
		// Border and title bar of the wrapper window Tk puts around a
		// toplevel; same order as _NET_FRAME_EXTENTS: left right top bottom.
		Tk_MakeWindowExist(tkwin);
		HWND hwnd = GetParent(TkWinGetHWND(Tk_WindowId(tkwin)));
		DWORD style = hwnd ? DWORD(GetWindowLongW(hwnd, GWL_STYLE)) : WS_OVERLAPPEDWINDOW;
		DWORD exStyle = hwnd ? DWORD(GetWindowLongW(hwnd, GWL_EXSTYLE)) : 0;
		RECT frame = { 0, 0, 0, 0 };

		if (AdjustWindowRectEx(&frame, style, FALSE, exStyle))
		{
			result.left = -frame.left;
			result.right = frame.right;
			result.width = -frame.top;
			result.height = frame.bottom;
		}
		setResult(ti, result);
#elif !defined(__APPLE__)
		if (!m_extents.isEmpty())
			setResult(ti, m_extents);
#else
		int geometry[4] = {};
		chesswizAquaGeometry(tkwin, 0, geometry);
		result.left = geometry[0]; result.right = geometry[1];
		result.width = geometry[2]; result.height = geometry[3];
		setResult(ti, result);
#endif

		return TCL_OK;
	}
#if !defined(_WIN32) && !defined(__WIN32__) && !defined(__APPLE__)
	else if (	strcasecmp(subcmd, "frameless") == 0
				|| strcasecmp(subcmd, "dialog") == 0
				|| strcasecmp(subcmd, "normal") == 0
				|| strcasecmp(subcmd, "toolbar") == 0
				|| strcasecmp(subcmd, "splash") == 0
				|| strcasecmp(subcmd, "notification") == 0
				|| strcasecmp(subcmd, "menu") == 0)
	{
		Window window = Tk_WindowId(tkwin);

		if (window == None)
		{
			Tk_MakeWindowExist(tkwin);
			window = Tk_WindowId(tkwin);
		}

//		if (window == None)
//			return tcl_error(ti, "window '%s' not yet realized", path);

		if (!Tk_IsTopLevel(tkwin))
			return tcl_error(ti, "'%s' isn't a top level window", path);

		Window parent = getParent(Tk_Display(tkmain), window);

		char const* prop = 0;

		switch (tolower(static_cast<unsigned char>(*subcmd)))
		{
			case 'd': prop = XA_NET_WM_WINDOW_TYPE_DIALOG; break;
			case 'f': prop = XA_NET_WM_WINDOW_TYPE_DIALOG; break;
			case 'm': prop = XA_NET_WM_WINDOW_TYPE_MENU; break;
			case 'n': prop = XA_NET_WM_WINDOW_TYPE_NORMAL; break;
			case 't': prop = XA_NET_WM_WINDOW_TYPE_TOOLBAR; break;
			case 's': prop = XA_NET_WM_WINDOW_TYPE_SPLASH; break;
		}

		if (!prop)
			return tcl_error(ti, "unknown decoration type '%s'", subcmd);

		rc = changeDecoration(tkmain, parent, prop);
	}
	else if (strcasecmp(subcmd, "setLeader") == 0)
	{
		if (!Tk_IsTopLevel(tkwin))
			return tcl_error(ti, "'%s' isn't a top level window", path);

		setClientLeader(tkwin, Tk_WindowId(tkwin));
	}
	else if (strcasecmp(subcmd, "raise") == 0)
	{
		raiseWindow(tkwin);
	}
	else if (strcasecmp(subcmd, "map") == 0)
	{
		Tk_MapWindow(tkwin);
	}
	else if (strcasecmp(subcmd, "sync") == 0)
	{
		XSynchronize(Tk_Display(tkmain), True);
	}
#else
	else if (strcasecmp(subcmd, "map") == 0)
	{
		Tk_MapWindow(tkwin);
	}
	else if (strcasecmp(subcmd, "raise") == 0)
	{
		Tk_RestackWindow(tkwin, Above, 0);
	}
	else if (strcasecmp(subcmd, "sync") == 0 || strcasecmp(subcmd, "setLeader") == 0)
	{
		// X11 synchronization and client leaders have no native equivalent.
	}
	else if (strcasecmp(subcmd, "frameless") == 0 || strcasecmp(subcmd, "normal") == 0
			|| strcasecmp(subcmd, "dialog") == 0 || strcasecmp(subcmd, "toolbar") == 0
			|| strcasecmp(subcmd, "splash") == 0 || strcasecmp(subcmd, "notification") == 0
			|| strcasecmp(subcmd, "menu") == 0)
	{
		if (!Tk_IsTopLevel(tkwin))
			return tcl_error(ti, "'%s' isn't a top level window", path);
#if defined(_WIN32) || defined(__WIN32__)
		Tcl_Obj* args[] =
		{
			Tcl_NewStringObj("wm", -1), Tcl_NewStringObj("attributes", -1),
			Tcl_NewStringObj(path, -1), Tcl_NewStringObj("-toolwindow", -1),
			Tcl_NewBooleanObj(strcasecmp(subcmd, "normal") != 0)
		};
		for (unsigned i = 0; i < 5; ++i)
			Tcl_IncrRefCount(args[i]);
		int result = Tcl_EvalObjv(ti, 5, args, TCL_EVAL_GLOBAL);
		for (unsigned i = 0; i < 5; ++i)
			Tcl_DecrRefCount(args[i]);
		if (result != TCL_OK)
			return result;
#elif defined(__APPLE__)
		bool plain = strcasecmp(subcmd, "frameless") == 0 || strcasecmp(subcmd, "splash") == 0
		    || strcasecmp(subcmd, "notification") == 0 || strcasecmp(subcmd, "menu") == 0;
		const char* style = plain ? "plain" : strcasecmp(subcmd, "normal") == 0 ? "document" : "floating";
		const char* attributes = plain ? "" : strcasecmp(subcmd, "normal") == 0 ? "standardDocument" : "standardFloating";
		Tcl_Obj* args[] = { Tcl_NewStringObj("::tk::unsupported::MacWindowStyle", -1),
		    Tcl_NewStringObj("style", -1), Tcl_NewStringObj(path, -1),
		    Tcl_NewStringObj(style, -1), Tcl_NewStringObj(attributes, -1) };
		for (unsigned i = 0; i < 5; ++i) Tcl_IncrRefCount(args[i]);
		int result = Tcl_EvalObjv(ti, 5, args, TCL_EVAL_GLOBAL);
		for (unsigned i = 0; i < 5; ++i) Tcl_DecrRefCount(args[i]);
		if (result != TCL_OK) return result;
#endif
	}

#endif
	else
	{
		return tcl_error(ti, Usage);
	}

	Tcl_SetResult(ti, (char*)(rc ? "1" : "0"), TCL_STATIC);

	return TCL_OK;
}


void
tk::window_manager_init(Tcl_Interp* ti)
{
#if defined(_WIN32) || defined(__WIN32__) || defined(__APPLE__)
	static bool logged = false;
	if (!logged && ::getenv("CHESSWIZ_LOG"))
	{
		fprintf(stderr, "Chesswiz: native window manager; X11 desktop, leaders and synchronization unavailable\n");
		logged = true;
	}
#endif
	tk_cmd = Tcl_CreateObjCommand(ti, "::scidb::tk::wm", cmdWM, 0, 0);
}

// vi:set ts=3 sw=3:
