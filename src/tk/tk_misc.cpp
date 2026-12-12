// ======================================================================
// Author : $Author$
// Version: $Revision: 961 $
// Date   : $Date: 2013-10-06 04:30:53 -0400 (Sun, 06 Oct 2013) $
// Url    : $URL$
// ======================================================================

// ======================================================================
// Copyright: (C) 2012-2013 Gregor Cramer
// Modified for Chesswiz, 2026; see docs/UPSTREAM.md
// ======================================================================

// ======================================================================
// This program is free software; you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation; either version 2 of the License, or
// (at your option) any later version.
// ======================================================================

#include "tk_init.h"

#include "tcl_base.h"

#include <tcl.h>
#include <tk.h>
#include <stdio.h>

using namespace tcl;

#ifdef _WIN32
// Tk Windows reports VK_MENU as its logical ALT_MASK in event state.
static int m_altModMask = 0x20000;
#elif defined(__APPLE__)
// Tk Aqua maps Option to Mod2; Command is Mod1.
static int m_altModMask = Mod2Mask;
#else
static int m_altModMask = Mod1Mask | Mod5Mask;
#endif


#if !defined(_WIN32) && !defined(__APPLE__)

# include <X11/keysym.h>

static KeySym
KeycodeToKeysym(Display* display, KeyCode keycode, int index)
{
	int keysyms_per_keycode_return = 0;
	KeySym* syms = XGetKeyboardMapping(display, keycode, 1, &keysyms_per_keycode_return);
	KeySym sym = NoSymbol;
	if (syms && index >= 0 && index < keysyms_per_keycode_return)
		sym = syms[index];
	if (syms)
		XFree(syms);
	return sym;
}


static void
initKeymapInfo(Tcl_Interp* ti)
{
	Display*				display			= Tk_Display(Tk_MainWindow(ti));
	XModifierKeymap*	modMap			= XGetModifierMapping(display);
	int					maxKeyPerMod	= modMap->max_keypermod;
	KeyCode*				keyCode			= modMap->modifiermap;
	bool					mod1Mask			= false;
	bool					mod5Mask			= false;

	m_altModMask = 0;

	for (int i = 0; i < 8*maxKeyPerMod; ++i, ++keyCode)
	{
		if (*keyCode)
		{
			KeySym keysym = KeycodeToKeysym(display, *keyCode, 0);

			switch (keysym)
			{
				case XK_Alt_L:
					m_altModMask |= (ShiftMask << (i/maxKeyPerMod));
					mod1Mask = true;
					break;

				case XK_Alt_R:
					m_altModMask |= (ShiftMask << (i/maxKeyPerMod));
					mod5Mask = true;
					break;
			}
		}
	}

	if (!mod1Mask)
		m_altModMask |= Mod1Mask;
	if (!mod5Mask)
		m_altModMask |= Mod5Mask;

	XFreeModifiermap(modMap);
}

#endif


static int
tkMisc(ClientData, Tcl_Interp* ti, int objc, Tcl_Obj* const objv[])
{
	static char const* Subcommands[] = 
	{
		"setClass", "shiftMask?", "lockMask?", "controlMask?", "altMask?", nullptr
	};
	enum { Cmd_SetClass, Cmd_ShiftMask, Cmd_LockMask, Cmd_ControlMask, Cmd_AltMask };

	if (objc < 2)
	{
		Tcl_WrongNumArgs(ti, 1, objv, "subcommand ?arg ...?");
		return TCL_ERROR;
	}

	int index;
	int result = Tcl_GetIndexFromObj(ti, objv[1], Subcommands, "subcommand", TCL_EXACT, &index);

	if (result != TCL_OK)
		return TCL_ERROR;

	switch (index)
	{
		case Cmd_SetClass:
		{
			char const*	path	= stringFromObj(objc, objv, 2);
			char const*	cls	= stringFromObj(objc, objv, 3);
			Tk_Window	tkwin	= Tk_NameToWindow(ti, path, Tk_MainWindow(ti));

			if (!tkwin)
				return TCL_ERROR;

			Tk_SetClass(tkwin, cls);
			break;
		}

		case Cmd_ShiftMask:
			Tcl_SetObjResult(ti, Tcl_NewIntObj(ShiftMask));
			break;

		case Cmd_LockMask:
			Tcl_SetObjResult(ti, Tcl_NewIntObj(LockMask));
			break;

		case Cmd_ControlMask:
			Tcl_SetObjResult(ti, Tcl_NewIntObj(ControlMask));
			break;

		case Cmd_AltMask:
			Tcl_SetObjResult(ti, Tcl_NewIntObj(m_altModMask));
			break;
	}

	return TCL_OK;
}


void
tk::miscInit(Tcl_Interp* ti)
{
#if !defined(_WIN32) && !defined(__APPLE__)
	initKeymapInfo(ti);
#endif

	tcl::createCommand(ti, "::scidb::tk::misc", tkMisc);
}

// vi:set ts=3 sw=3:
