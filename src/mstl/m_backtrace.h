// ======================================================================
// Author : $Author$
// Version: $Revision: 1372 $
// Date   : $Date: 2017-08-04 13:56:11 -0400 (Fri, 04 Aug 2017) $
// Url    : $URL$
// ======================================================================

// ======================================================================
// Copyright: (C) 2009-2013 Gregor Cramer
// Modified for Chesswiz, 2026; see docs/UPSTREAM.md
// ======================================================================

// ======================================================================
// This program is free software; you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation; either version 2 of the License, or
// (at your option) any later version.
// ======================================================================

#ifndef _mstl_backtrace_included
#define _mstl_backtrace_included

#include "m_types.h"

namespace mstl {

class ostringstream;
class string;
template <typename T, bool Zero> class chunk_allocator;

class backtrace
{
public:

	explicit backtrace(bool wanted);
	backtrace(backtrace const& v);
	~backtrace() throw();

	bool empty() const;

	backtrace const& operator=(backtrace const& v);
	void text_write(ostringstream& os, unsigned skip = 0) const;
	void clear();

	static bool is_debug_mode();
	static void enable(bool flag = true);
	static void disable();

private:

	// Keep the class layout invariant across -O0 and -O2 translation units
	// so mstl::exception has a single ABI regardless of per-file optimization.
	typedef chunk_allocator<char,false> allocator;

	void symbols();
#ifdef __unix__
	bool symbols_gdb();
	bool symbols_linux();
#endif

	void*			m_addresses[64];	///< Addresses of each function on the stack.
	char*			m_symbols[64];		///< Symbols corresponding to each address.
	unsigned		m_nframes;			///< Number of addresses in m_addresses.
	allocator*	m_allocator;		///< Allocator for symbols.
	unsigned		m_skip;				///< Skip first m_skip symbols.
	string*		m_trace;				///< Result of text_write().

	static bool m_isEnabled;
};

} // namespace mstl

#endif // _mstl_backtrace_included

// vi:set ts=3 sw=3:
