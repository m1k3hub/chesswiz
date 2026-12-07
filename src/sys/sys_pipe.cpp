// ======================================================================
// Author : $Author$
// Version: $Revision: 1042 $
// Date   : $Date: 2015-03-15 12:49:22 -0400 (Sun, 15 Mar 2015) $
// Url    : $URL$
// ======================================================================

// ======================================================================
// Copyright: (C) 2010-2013 Gregor Cramer
// Modified for Chesswiz, 2026; see docs/UPSTREAM.md
// ======================================================================

// ======================================================================
// This program is free software; you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation; either version 2 of the License, or
// (at your option) any later version.
// ======================================================================

#include "sys_pipe.h"

#include "../tcl/tcl_exception.h" // lives in src/tcl (Makefile adds -I../tcl)
#include "../tcl/tcl_base.h"     // lives in src/tcl (Makefile adds -I../tcl)

#include "m_assert.h"

#include <tcl.h>

using namespace sys::pipe;


static void
action(ClientData data, int mask)
{
	M_ASSERT(mask == TCL_READABLE);

	char c;

	if (Tcl_Read(reinterpret_cast<Pipe*>(data)->channel(), &c, 1) != -1)
	{
		// This is a Tcl channel handler: a script callback that raises an
		// error (a destroyed progress dialog, a stopped engine) throws a
		// C++ exception here. Letting it unwind through Tcl's C event loop
		// reaches std::terminate and aborts the whole process, so report it
		// as a background error like any other failing script callback.
		try
		{
			reinterpret_cast<Pipe*>(data)->available(c);
		}
		catch (mstl::exception const& exc)
		{
			Tcl_Interp* ti = ::tcl::interp();
			if (*Tcl_GetStringResult(ti) == '\0')
				Tcl_SetObjResult(ti, Tcl_NewStringObj(exc.what(), -1));
			Tcl_BackgroundError(ti);
		}
		catch (...)
		{
			Tcl_BackgroundError(::tcl::interp());
		}
	}
}


Pipe::Pipe() :m_chan(makeChannel(createPipe())) {}

bool Pipe::isClosed() const { return m_chan == 0; }
Tcl_Channel Pipe::channel() { return m_chan; }


Pipe::~Pipe() throw()
{
	if (m_chan)
		Tcl_DeleteChannelHandler(m_chan, action, this);
	close();
}


Tcl_Channel
Pipe::makeChannel(intptr_t fd)
{
	Tcl_Channel chan = Tcl_MakeFileChannel(reinterpret_cast<ClientData>(fd), TCL_READABLE);

	Tcl_CreateChannelHandler(chan, TCL_READABLE, action, this);
	Tcl_SetChannelOption(0, chan, "-blocking", "no");
	Tcl_SetChannelOption(0, chan, "-encoding", "binary");
	Tcl_SetChannelOption(0, chan, "-translation", "binary binary");

	return chan;
}


void
Pipe::close()
{
	if (m_chan)
	{
		Tcl_Close(0, m_chan);
		m_chan = 0;
		closeHandles();
		m_fd[0] = m_fd[1] = -1;
	}
}


#ifdef __WIN32__

# include <windows.h>
# include <io.h>
# include <fcntl.h> // _O_BINARY

intptr_t
Pipe::createPipe()
{
	if (::_pipe(m_fd, 256, _O_BINARY) == -1)
		M_RAISE("pipe() failed");

	return ::_get_osfhandle(m_fd[0]);
}

#elif defined(__unix__) || defined(__APPLE__)

# include <unistd.h>

intptr_t
Pipe::createPipe()
{
	if (::pipe(m_fd) == -1)
		M_RAISE("pipe() failed");

	return intptr_t(m_fd[0]);
}

#else

# error "Unsupported platform"

#endif

bool
Pipe::send(unsigned char c)
{
	M_REQUIRE(!isClosed());
	return ::write(m_fd[1], &c, 1) == 1;
}


void
Pipe::closeHandles()
{
	// Tcl_Close(0, m_chan) already closed the read end (m_fd[0]) owned by the Tcl channel.
	if (m_fd[1] >= 0)
		::close(m_fd[1]);
}

// vi:set ts=3 sw=3:
