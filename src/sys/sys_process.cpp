// ======================================================================
// Author : $Author$
// Version: $Revision: 1502 $
// Date   : $Date: 2018-07-16 08:55:14 -0400 (Mon, 16 Jul 2018) $
// Url    : $URL$
// ======================================================================

// ======================================================================
// Copyright: (C) 2011-2017 Gregor Cramer
// Modified for Chesswiz, 2026; see docs/UPSTREAM.md
// ======================================================================

// ======================================================================
// This program is free software; you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation; either version 2 of the License, or
// (at your option) any later version.
// ======================================================================

#include "sys_process.h"
#include "sys_thread.h"
#include "sys_file.h"
#include "sys_base.h"

#include "../tcl/tcl_exception.h" // lives in src/tcl (Makefile adds -I../tcl)
#include "../tcl/tcl_base.h"     // lives in src/tcl (Makefile adds -I../tcl)

#include "m_string.h"
#include "m_map.h"

#include <tcl.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

//#define DEBUG

#ifdef DEBUG
# include <stdio.h>
# undef DEBUG
# define DEBUG(x) x
#else
# define DEBUG(x)
#endif

using namespace sys;


typedef mstl::map<int, ::sys::Process*> ProcessMap;
static ProcessMap m_processMap;


#ifndef __WIN32__

# include <signal.h>
# include <sys/types.h>
# include <sys/wait.h>
# include <unistd.h>
# include <errno.h>
# include <fcntl.h>

static bool m_childHandlerHooked = false;
static int m_childPipe[2] = { -1, -1 };
static Tcl_Channel m_childChannel = 0;
static volatile sig_atomic_t m_childPending = 0;


static void handleChildStatus(Process* process, pid_t pid, int status);
static void drainChildEvents();


// A SIGCHLD can arrive in the middle of anything, on the main thread or on a
// worker thread. Neither Tcl nor the process map is reentrant: calling
// Tcl_DoWhenIdle() here used to splice an idle handler into a list the main
// thread was modifying, and walking the map raced with an insertion or an
// erase. Both corrupt the idle list, and TclServiceIdle() then called a
// garbage (often null) handler: an intermittent SIGSEGV, or an endless loop
// over a list that points back at itself.
//
// Only async-signal-safe work is allowed here: remember that something
// happened and wake the interpreter through a pipe. drainChildEvents() does
// the waiting and the Tcl calls, on the main thread.
static void
trapChildEvent(int signum)
{
	int savedErrno = errno;

	m_childPending = 1;

	if (m_childPipe[1] >= 0)
	{
		char byte = 0;
		ssize_t written = ::write(m_childPipe[1], &byte, 1);
		(void) written; // a full pipe already has a wakeup queued
	}

	errno = savedErrno;
}


// Only our own processes are waited for, by pid: waitpid(-1) also took the
// exit status of children that Tcl's exec waits for, which then failed with
// ECHILD and could not tell success from failure.
//
// This runs on the main thread, either from the wakeup channel handler or from
// a reader that is about to look at a process. A status can only be observed
// after the child changed state, so a reader that drains first sees a dead
// process before it sees the end of its output pipe.
static void
drainChildEvents()
{
	m_childPending = 0;

	if (m_childPipe[0] >= 0)
	{
		char buffer[64];

		while (::read(m_childPipe[0], buffer, sizeof(buffer)) > 0)
			; // a wakeup says nothing: the statuses are in the kernel
	}

	for (ProcessMap::const_iterator i = m_processMap.begin(); i != m_processMap.end(); ++i)
	{
		int status;

		if (i->second && waitpid(i->first, &status, WNOHANG | WUNTRACED | WCONTINUED) > 0)
			handleChildStatus(i->second, i->first, status);
	}
}


static void
childEventReady(ClientData, int)
{
	drainChildEvents();
}


static void
installChildHandler()
{
	if (m_childHandlerHooked)
		return;

	if (::pipe(m_childPipe) == 0)
	{
		for (unsigned i = 0; i < 2; ++i)
		{
			int flags = ::fcntl(m_childPipe[i], F_GETFL);

			if (flags != -1)
				::fcntl(m_childPipe[i], F_SETFL, flags | O_NONBLOCK);

			flags = ::fcntl(m_childPipe[i], F_GETFD);

			if (flags != -1)
				::fcntl(m_childPipe[i], F_SETFD, flags | FD_CLOEXEC);
		}

		m_childChannel = Tcl_MakeFileChannel(
			reinterpret_cast<ClientData>(intptr_t(m_childPipe[0])), TCL_READABLE);
	}

	if (m_childChannel)
	{
		Tcl_RegisterChannel(::sys::tcl::interp(), m_childChannel);
		Tcl_CreateChannelHandler(m_childChannel, TCL_READABLE, ::childEventReady, 0);
		Tcl_SetChannelOption(0, m_childChannel, "-blocking", "no");
		Tcl_SetChannelOption(0, m_childChannel, "-encoding", "binary");
		Tcl_SetChannelOption(0, m_childChannel, "-translation", "binary binary");
	}
	else
	{
		m_childPipe[1] = -1; // no wakeup; readers drain instead
	}

	struct sigaction action;
	::memset(&action, 0, sizeof(action));
	sigemptyset(&action.sa_mask);
	action.sa_handler = ::trapChildEvent;
	action.sa_flags = SA_RESTART;
	::sigaction(SIGCHLD, &action, 0);

	m_childHandlerHooked = true;
}


static void
handleChildStatus(Process* process, pid_t pid, int status)
{
	if (WIFEXITED(status))
	{
		process->signalExited(WEXITSTATUS(status));
	}
	else if (WIFSTOPPED(status))
	{
		process->signalStopped();
	}
	else if (WIFCONTINUED(status))
	{
		process->signalResumed();
	}
	else if (WIFSIGNALED(status))
	{
		if (WCOREDUMP(status) || WTERMSIG(status) == SIGABRT)
		{
			process->signalCrashed();
		}
		else
		{
			char const* signal = 0;
			char buf[100];

			switch (WTERMSIG(status))
			{
				case SIGQUIT: signal = "QUIT"; break;
				case SIGKILL: signal = "KILL"; break;
				case SIGTERM: signal = "TERM"; break;

				default:
					snprintf(buf, sizeof(buf), "%d", int(pid));
					signal = buf;
					break;
			}

			process->signalKilled(signal);
		}
	}
}

#endif


namespace {

#ifdef __WIN32__

# include <windows.h>


static Process::Priority
getPriority(DWORD pid)
{
	HANDLE hProcess = OpenProcess(PROCESS_QUERY_INFORMATION, false, pid);

	if (!hProcess)
		return Process::Unknown;

	unsigned priorityClass = GetPriorityClass(hProcess);

	CloseHandle(hProcess);

	switch (priorityClass)
	{
		case NORMAL_PRIORITY_CLASS:	return Process::Normal;
		case IDLE_PRIORITY_CLASS:		return Process::Idle;
		case HIGH_PRIORITY_CLASS:		return Process::High;
	}

	return Process::Unknown;
}


static bool
setPriority(DWORD pid, Process::Priority priority)
{
	HANDLE hProcess = OpenProcess(PROCESS_SET_INFORMATION, false, pid);

	if (!hProcess)
		return false;

	unsigned priorityClass;

	switch (priority)
	{
		case Process::Normal:	priorityClass = NORMAL_PRIORITY_CLASS; break;
		case Process::Idle:		priorityClass = IDLE_PRIORITY_CLASS; break;
		case Process::High:		priorityClass = HIGH_PRIORITY_CLASS; break;
		case Process::Unknown:	return false;
	}

	SetPriorityClass(hProcess, priorityClass);
	CloseHandle(hProcess);

	return true;
}


// Windows has no SIGCHLD: the end of the output pipe is the only sign that a
// child is gone. Give the exit a moment to land, it can trail the pipe.
static bool
getExitCode(DWORD pid, DWORD& code)
{
	HANDLE hProcess = OpenProcess(PROCESS_QUERY_INFORMATION | SYNCHRONIZE, false, pid);

	if (!hProcess)
		return false;

	bool exited = WaitForSingleObject(hProcess, 200) == WAIT_OBJECT_0
					&& GetExitCodeProcess(hProcess, &code);

	CloseHandle(hProcess);
	return exited;
}

#else

# include <sys/resource.h>
# include <errno.h>


static Process::Priority
getPriority(int pid)
{
	errno = 0;
	return Process::Priority(getpriority(PRIO_PROCESS, pid));
}


static bool
setPriority(int pid, Process::Priority priority)
{
	return setpriority(PRIO_PROCESS, pid, priority) == 0;
}

#endif


struct DString
{
	Tcl_DString str;

	DString()	{ Tcl_DStringInit(&str); }
	~DString()	{ Tcl_DStringFree(&str); }

	operator Tcl_DString* ()	{ return &str; }
	operator char const* ()		{ return Tcl_DStringValue(&str); }
	operator bool ()				{ return Tcl_DStringLength(&str) > 0; }

	int length()					{ return Tcl_DStringLength(&str); }
};

} // namespace


static void
readHandler(ClientData clientData, int)
{
	try
	{
#ifndef __WIN32__
		// Wakeups are normally drained by the event loop before it services a
		// channel, but a status can also be pending from a signal that arrived
		// after the loop woke up. Apply it first: an exited process must look
		// dead here, so a reader sees the end of its output as a close, not as
		// a read that returned nothing.
		if (m_childPending)
			::drainChildEvents();
#endif

		Process* process = reinterpret_cast<Process*>(clientData);

#ifdef __WIN32__
		// A channel at its end stays readable. Without this the handler fires
		// forever, starves all idle work, and nobody hears about the exit.
		if (process->isRunning() && !process->isAlive())
			process->signalEndOfOutput();
#endif

		if (process->isRunning())
			process->readyRead();
		else
			process->close();
	}
	catch (mstl::exception const& exc)
	{
		Tcl_SetObjResult(::tcl::interp(), Tcl_NewStringObj(exc.what(),  -1));
		Tcl_BackgroundError(::tcl::interp());
	}
}


Process::Process(Command const& command, mstl::string const& directory)
	:m_chan(0)
	,m_pid(-1)
	,m_buffer(new Tcl_DString)
	,m_exitStatus(0)
	,m_signalCrashed(false)
	,m_signalKilled(false)
	,m_pipeClosed(false)
	,m_running(false)
	,m_stopped(false)
	,m_calledExited(false)
{
	M_REQUIRE(Thread::insideMainThread());

#ifndef __WIN32__
	// trap child events, e.g. crashes
	::installChildHandler();
#endif

	Tcl_DStringInit(m_buffer);

	DString dir, cwd;
	Tcl_TranslateFileName(::sys::tcl::interp(), directory, dir);

	if (!directory.empty() && Tcl_GetCwd(::sys::tcl::interp(), cwd) && cwd)
		Tcl_Chdir(dir);

	char const* argv[command.size()];
	DString buf[128];
	unsigned i = 0;
	unsigned n = 0;

	for ( ; i < command.size() && file::access(command[i], file::Existence); ++i)
	{
		if (n == sizeof(buf)/sizeof(buf[0]))
		{
			for (unsigned k = 0; k < n; ++k)
				Tcl_DStringFree(buf[k]);
			TCL_RAISE("too many commands");
		}

		Tcl_TranslateFileName(::sys::tcl::interp(), command[i], buf[n]);
		argv[i] = buf[n++];

		if (file::access(command[i], file::Executable))
			m_program.assign(command[i]);
	}

	for ( ; i < command.size(); ++i)
		argv[i] = command[i];

	m_chan = Tcl_OpenCommandChannel(	::sys::tcl::interp(),
												command.size(), argv,
												TCL_STDIN | TCL_STDOUT | TCL_STDERR | TCL_ENFORCE_MODE);

	for (unsigned k = 0; k < n; ++k)
		Tcl_DStringFree(buf[k]);

	if (cwd)
		Tcl_Chdir(cwd);

	if (!m_chan)
		TCL_RAISE("cannot create process: %s", Tcl_PosixError(::sys::tcl::interp()));

	Tcl_SetChannelOption(::sys::tcl::interp(), m_chan, "-buffering", "line");
	Tcl_SetChannelOption(::sys::tcl::interp(), m_chan, "-blocking", "no");
	Tcl_SetChannelOption(::sys::tcl::interp(), m_chan, "-translation", "auto");
	Tcl_RegisterChannel(::sys::tcl::interp(), m_chan);

#ifdef Tcl_PidObjCmd__is_not_hidden

	extern "C" { int Tcl_PidObjCmd(ClientData, Tcl_Interp*, int, Tcl_Obj* const[]); }

	Tcl_Obj* channelName = Tcl_NewStringObj(Tcl_GetChannelName(m_chan), -1);
	Tcl_IncrRefCount(channelName);
	m_pid = Tcl_PidObjCmd(0, ::sys::tcl::interp(), 1, &channelName);
	Tcl_DecrRefCount(channelName);

#else

	Tcl_Obj* pidCmd	= ::tcl::incrRef(::tcl::newObj("::pid"));
	Tcl_Obj* chanName	= ::tcl::incrRef(::tcl::newObj(Tcl_GetChannelName(m_chan)));
	Tcl_Obj* result	= nullptr;

	try
	{
		result = ::tcl::call(__func__, pidCmd, chanName, nullptr);
	}
	catch (::tcl::Error const&)
	{
		result = nullptr;
	}

	if (result == 0)
	{
		mstl::string pidStr(::tcl::asString(pidCmd));
		mstl::string chanStr(::tcl::asString(chanName));
		::tcl::decrRef(pidCmd);
		::tcl::decrRef(chanName);
		TCL_RAISE("tcl::invoke(\"%s %s\") failed", pidStr.c_str(), chanStr.c_str());
	}

	if (Tcl_GetLongFromObj(::sys::tcl::interp(), result, &m_pid) != TCL_OK)
	{
		mstl::string pidStr(::tcl::asString(pidCmd));
		mstl::string resStr(::tcl::asString(result));
		::tcl::decrRef(pidCmd);
		::tcl::decrRef(chanName);
		TCL_RAISE("%s should return long (instead of '%s')", pidStr.c_str(), resStr.c_str());
	}

	::tcl::decrRef(pidCmd);
	::tcl::decrRef(chanName);

#endif

	Tcl_CreateChannelHandler(m_chan, TCL_READABLE, ::readHandler, this);
	Tcl_CreateCloseHandler(m_chan, closeHandler, this);

	m_processMap[m_pid] = this;
	m_running = true;
}


Process::~Process()
{
	// A stop/resume signal schedules a deferred callback. The engine can be
	// powered down before that callback runs, and it would then use this
	// object after it is gone; cancel it while the token is still valid.
	Tcl_CancelIdleCall(callStopped, this);
	Tcl_CancelIdleCall(callResumed, this);
	Tcl_DStringFree(m_buffer);
	delete m_buffer;
	m_processMap.erase(m_pid);
	m_calledExited = true; // process is destroyed by user
	close();
}


bool
Process::isAlive() const
{
	return m_chan && Tcl_Eof(m_chan) == 0;
}


Process::Priority
Process::priority() const
{
	if (!isAlive())
		return Unknown;

	return ::getPriority(m_pid);
}


void
Process::setPriority(Priority priority)
{
	M_REQUIRE(priority != Unknown);

	// Priority is a hint: unprivileged users may not raise it (EACCES), and a
	// refusal must not stop the engine from analysing.
	if (isAlive())
		::setPriority(m_pid, priority);
}


int
Process::gets(mstl::string& result)
{
	Tcl_DStringTrunc(m_buffer, 0);

	int bytesRead = Tcl_Gets(m_chan, m_buffer);

	if (bytesRead >= 0)
	{
		result.assign(static_cast<char const*>(Tcl_DStringValue(m_buffer)), Tcl_DStringLength(m_buffer));
	}
	else if (!Tcl_InputBlocked(m_chan) && !Tcl_Eof(m_chan))
	{
		if (!isAlive() || isStopped())
			return -1;

		Tcl_ResetResult(::sys::tcl::interp());
		Tcl_AppendResult(	::sys::tcl::interp(),
								"read error occured: ",
								Tcl_PosixError(::sys::tcl::interp()),
								static_cast<char*>(nullptr));
		Tcl_BackgroundError(::sys::tcl::interp());

		DEBUG(fprintf(	stderr,
							"%s: read error occurred (%s)",
							__func__,
							Tcl_PosixError(::sys::tcl::interp())));

		close();
	}

	return bytesRead;
}


int
Process::puts(mstl::string const& msg)
{
	if (!isRunning() || !isAlive() || isStopped())
		return -1;

	if (msg.empty())
		return 0;

	int bytesWritten = write(msg.c_str(), msg.size());

	if (bytesWritten == -1)
		return -1;

	if (msg.back() != '\n')
	{
		int numBytes = write("\n", 1);

		if (numBytes == -1)
			return -1;

		bytesWritten += numBytes;
	}

	return bytesWritten;
}


// Closing a pipeline channel detaches its child, and close() drops the pid
// from the map, so nobody waited for an engine that was stopped: it stayed a
// zombie until the next pipeline opened. Wait for that pid ourselves, shortly
// after the kill or the pipe end lands, retrying a few times for a slow exit.
// A pid Tcl reaped first just fails with ECHILD.
#ifndef __WIN32__
struct ReapEntry { pid_t pid; int left; };

static void
reapChild(ClientData data)
{
	ReapEntry* entry = static_cast<ReapEntry*>(data);
	int status;
	pid_t rc = waitpid(entry->pid, &status, WNOHANG);

	if (rc == 0 && --entry->left > 0)
	{
		Tcl_CreateTimerHandler(500, reapChild, entry);
		return;
	}

	delete entry;
}
#endif


static void
scheduleReap(long pid)
{
#ifndef __WIN32__
	if (pid > 0)
	{
		ReapEntry* entry = new ReapEntry;
		entry->pid = pid_t(pid);
		entry->left = 6;
		Tcl_CreateTimerHandler(50, reapChild, entry);
	}
#else
	(void) pid;
#endif
}


void
Process::close()
{
	scheduleReap(m_pid);
	// kill() clears m_pid. Remove the original PID now, before a late
	// SIGCHLD could find this object after exited() deletes it.
	m_processMap.erase(m_pid);
	Tcl_CancelIdleCall(callStopped, this);
	Tcl_CancelIdleCall(callResumed, this);
	if (m_chan)
	{
		Tcl_DeleteChannelHandler(m_chan, ::readHandler, this);
		Tcl_DeleteCloseHandler(m_chan, closeHandler, this);

		// Unregistering a command pipeline channel waits for the child process
		// to exit (Tcl cleans up the children of the pipeline). An engine which
		// is still searching, or one which never received "quit", therefore
		// blocked the application in close() for as long as it kept running
		// (the analysis pane froze for minutes with "go infinite" still
		// running, F-11). Kill the child first: what was written for it has
		// already been handed to the pipe (the channel is blocking), and after
		// the kill the channel cannot wait for it any more. The interpreter
		// state is restored because closing a pipeline may leave the reason
		// for the abnormal end of the child in the result.
		Tcl_Interp* interp = ::sys::tcl::interp();
		Tcl_InterpState state = Tcl_SaveInterpState(interp, TCL_OK);

		kill();
		Tcl_UnregisterChannel(interp, m_chan);
		Tcl_RestoreInterpState(interp, state);
		m_chan = 0;
	}

	// exited() may delete this process (Engine::exited does). Finish all
	// teardown before notifying the owner; never touch members afterwards.
	kill();
	if (!m_calledExited)
	{
		m_calledExited = true;
		exited();
	}
}


int
Process::write(char const* msg, int size)
{
	int bytesWritten = Tcl_WriteChars(m_chan, msg, size);

	if (bytesWritten == -1)
	{
		if (isAlive())
		{
			Tcl_ResetResult(::sys::tcl::interp());
			Tcl_AppendResult(	::sys::tcl::interp(),
									"write error occured: ",
									Tcl_PosixError(::sys::tcl::interp()),
									static_cast<char*>(nullptr));
			Tcl_BackgroundError(::sys::tcl::interp());

			DEBUG(fprintf(	stderr,
								"%s: write error occurred (%s)",
								__func__,
								Tcl_PosixError(::sys::tcl::interp())));

			close();
		}

		return -1;
	}

	return bytesWritten;
}


void
Process::stop()
{
	M_REQUIRE(isRunning());

	if (!m_stopped && m_pid > 0)
	{
#ifdef __WIN32__
#else
		::kill(m_pid, SIGSTOP);
#endif
	}
}


void
Process::resume()
{
	M_REQUIRE(isRunning());

#ifdef __WIN32__
#else
	// SIGCHLD acknowledges STOP/CONT asynchronously. A resume can precede
	// the STOP acknowledgement, and the caller may write immediately after
	// resuming. Send CONT regardless of the cached state and accept writes
	// as soon as the kernel accepts it.
	if (m_pid > 0 && ::kill(m_pid, SIGCONT) == 0)
		m_stopped = false;
#endif
}


void
Process::kill()
{
	// Zero/negative POSIX selectors signal groups or multiple processes.
	if (m_pid > 0)
	{
#ifdef __WIN32__
		// no POSIX kill(); terminate the child via its process handle
		if (HANDLE hProcess = OpenProcess(PROCESS_TERMINATE, false, m_pid))
		{
			TerminateProcess(hProcess, 1);
			CloseHandle(hProcess);
		}
#else
		::kill(m_pid, SIGKILL);
#endif
	}
	m_pid = -1;
}


void
Process::closeHandler(void* clientData)
{
	Process* process = reinterpret_cast<Process*>(clientData);

	scheduleReap(process->m_pid);
	process->m_calledExited = true;
	process->m_pipeClosed = true;
	process->exited();
}


#ifdef __WIN32__
void
Process::signalEndOfOutput()
{
	DWORD code = 0;

	if (!::getExitCode(m_pid, code))
	{
		m_running = false;
		m_pipeClosed = true; // still there, but it has closed its output
	}
	else if (code >= 0xC0000000u)
	{
		signalCrashed(); // an unhandled exception ends with its NTSTATUS
	}
	else
	{
		signalExited(int(code));
	}
}
#endif


void
Process::signalExited(int status)
{
	DEBUG(fprintf(stderr, "process exited with error status %d\n", status));
	m_running = false;
	m_exitStatus = status;
}


void
Process::signalCrashed()
{
	DEBUG(fprintf(stderr, "process core dumped\n"));
	m_running = false;
	m_signalCrashed = true;
}


void
Process::signalKilled(char const* signal)
{
	DEBUG(fprintf(stderr, "process is killed by signal %s\n", signal));
	m_running = false;
	m_signalKilled = true;
}


void
Process::signalStopped()
{
	DEBUG(fprintf(stderr, "process stopped\n"));
	m_stopped = true;
	Tcl_DoWhenIdle(callStopped, this);
}


void
Process::signalResumed()
{
	DEBUG(fprintf(stderr, "process resumed\n"));
	m_stopped = false;
	Tcl_DoWhenIdle(callResumed, this);
}


void
Process::callStopped(void* clientData)
{
	// This runs from Tcl's event loop, not from a Tcl command. An exception
	// escaping it would unwind through Tcl and terminate the process, so
	// report a failed engine callback the way Tcl reports any other
	// background failure.
	try
	{
		static_cast<Process*>(clientData)->stopped();
	}
	catch (mstl::exception const& exc)
	{
		Tcl_SetObjResult(::tcl::interp(), Tcl_NewStringObj(exc.what(), -1));
		Tcl_BackgroundError(::tcl::interp());
	}
}


void
Process::callResumed(void* clientData)
{
	try
	{
		static_cast<Process*>(clientData)->resumed();
	}
	catch (mstl::exception const& exc)
	{
		Tcl_SetObjResult(::tcl::interp(), Tcl_NewStringObj(exc.what(), -1));
		Tcl_BackgroundError(::tcl::interp());
	}
}

// vi:set ts=3 sw=3:
