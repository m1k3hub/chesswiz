// ======================================================================
// This program is free software; you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation; either version 2 of the License, or
// (at your option) any later version.
// ======================================================================

#ifndef _sci_enums_included
#define _sci_enums_included

#include "db_common.h"
#include "db_exception.h"

// Conversion of enumeration values as stored in .sci/.scn files. These values are
// indexing lookup tables afterwards, so a damaged file must not provide values
// out of range. An unusable value is mapped to "unknown"; only an unusable variant
// is an error, because the games cannot be decoded without it.

namespace db {
namespace sci {
namespace enums {

inline country::Code toCountry(unsigned n)	{ return n <= country::LAST ? country::Code(n) : country::Unknown; }
inline title::ID toTitle(unsigned n)			{ return n < title::Last ? title::ID(n) : title::None; }
inline species::ID toSpecies(unsigned n)		{ return n <= species::Program ? species::ID(n) : species::Unspecified; }
inline sex::ID toSex(unsigned n)					{ return n <= sex::Female ? sex::ID(n) : sex::Unspecified; }
inline type::ID toType(unsigned n)				{ return n <= type::LAST ? type::ID(n) : type::Unspecific; }
inline event::Type toEventType(unsigned n)	{ return n <= event::Schev ? event::Type(n) : event::Unknown; }
inline time::Mode toTimeMode(unsigned n)		{ return n <= time::Corr ? time::Mode(n) : time::Unknown; }

inline variant::Type
toVariant(unsigned index)
{
	if (index >= variant::NumberOfVariants)
		IO_RAISE(Index, Corrupted, "invalid variant (%u)", index);

	return variant::fromIndex(index);
}

} // namespace enums
} // namespace sci
} // namespace db

#endif // _sci_enums_included

// vi:set ts=3 sw=3:
