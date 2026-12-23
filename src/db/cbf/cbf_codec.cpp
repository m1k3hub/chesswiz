// ======================================================================
// Author : $Author$
// Version: $Revision: 1383 $
// Date   : $Date: 2017-08-06 13:18:29 -0400 (Sun, 06 Aug 2017) $
// Url    : $URL$
// ======================================================================

// ======================================================================
//    _/|            __
//   // o\         /    )           ,        /    /
//   || ._)    ----\---------__----------__-/----/__-
//   //__\          \      /   '  /    /   /    /   )
//   )___(     _(____/____(___ __/____(___/____(___/_
// ======================================================================

// ======================================================================
// Copyright: (C) 2013 Gregor Cramer
// Modified for Chesswiz, 2026; see docs/UPSTREAM.md
// ======================================================================

// ======================================================================
// This program is free software; you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation; either version 2 of the License, or
// (at your option) any later version.
// ======================================================================

#include "cbf_codec.h"
#include "cbf_decoder.h"

#include "db_tag_set.h"
#include "db_reader.h"
#include "db_exception.h"

#include "u_byte_stream.h"
#include "u_progress.h"
#include "u_misc.h"

#include "sys_utf8_codec.h"
#include "sys_utf8.h"
#include "sys_file.h"

#include "m_vector.h"
#include "m_utility.h"
#include "m_fstream.h"

#include <ctype.h>
#include <stdlib.h>

using namespace db;
using namespace db::cbf;
using namespace util;


static db::tag::TagSet m_infoTags;


static void
xorBuffer(Byte* buf, unsigned bufLen, Byte xorMask)
{
	for (int i = bufLen - 1; i >= 0; --i, xorMask *= 3)
		buf[i] ^= xorMask;
}


static bool
extractRoundNumber(mstl::string& str, unsigned& round, unsigned& subround)
{
	char* s = str.begin();
	char* e = str.end();

	while (s < e)
	{
		if (*s == '(')
		{
			char* anchor = s++;

			bool valid	= true;
			bool mslash	= false;

			// allow "(m/X)"
			if (s[0] == 'm' && s[1] == '/')
			{
				s += 2;
				mslash = true;
			}

			while (s < e && *s != ')')
			{
				char c = *s++;

				if (!isdigit(c) && c != '.' && c != '/' && c != '\\')
				{
					valid = false;
					break;
				}
			}

			if (valid && *s == ')')
			{
				e = s + 1;
				s = anchor;

				if (mslash)
					s += 2;

				// remove the round numbers from between the parathesis and seperators
				while (s < e && !isdigit(*s))
					++s;

				if (s < e)
				{
					char* end;
					round = strtol(s, &end, 10);

					if (end < e)
					{
						s = end;

						while (s < e && !isdigit(*s))
							++s;

						if (s < e)
							subround = strtol(s, &end, 10);
					}
				}

				if (anchor > str.begin() && isspace(s[-1]) && isspace(*e))
					++e;

				str.erase(anchor, e);
				return true;
			}
		}

		s++;
	}

	return false;
}


#if 0
static bool
extractAnnotator(mstl::string& source, mstl::string& annotator)
{
	char* s = source.data();

	s = ::strchr(s, '[');

	if (s)
	{
		char* e = ::strchr(s + 1, ']');

		if (e)
		{
			annotator.assign(s + 1, e);
			annotator.trim();

			if (!annotator.empty() && isalpha(annotator[0]))
			{
				if (s > source.begin() && isspace(s[-1]) && isspace(e[1]))
					++e;

				source.erase(s, e + 1);
				source.trim();
				return true;
			}
		}
	}

	return false;
}
#endif


unsigned Codec::maxGameRecordLength() const	{ return 0xffff; }
unsigned Codec::maxGameCount() const			{ return 0xffff; }
unsigned Codec::maxGameLength() const			{ return (1 << 16) - 1; }
unsigned Codec::maxPlayerCount() const			{ return (1 << 24) - 1; }
unsigned Codec::maxEventCount() const			{ return (1 << 24) - 1; }
unsigned Codec::maxSiteCount() const			{ return (1 << 24) - 1; }
unsigned Codec::maxAnnotatorCount() const		{ return (1 << 24) - 1; }
unsigned Codec::minYear() const					{ return 0; }
unsigned Codec::maxYear() const					{ return uint16_t(2047); }
unsigned Codec::maxDescriptionLength() const	{ return 0; }
mstl::string const& Codec::defaultEncoding() const { return sys::utf8::Codec::dos(); }


unsigned
Codec::gameFlags() const
{
	return 0;
}


Codec::Codec()
	:m_codec(0)
	,m_encoding(::sys::utf8::Codec::dos())
	,m_numGames(0)
	,m_nextOffset(0)
	,m_isWritable(false)
{
	if (::m_infoTags.none())
	{
		::m_infoTags.set(tag::Event);
		::m_infoTags.set(tag::Site);
		::m_infoTags.set(tag::Date);
		::m_infoTags.set(tag::Round);
		::m_infoTags.set(tag::White);
		::m_infoTags.set(tag::Black);
		::m_infoTags.set(tag::Result);
		::m_infoTags.set(tag::Annotator);
		::m_infoTags.set(tag::Eco);
		::m_infoTags.set(tag::WhiteElo);
		::m_infoTags.set(tag::BlackElo);
		::m_infoTags.set(tag::EventCountry);
		::m_infoTags.set(tag::Mode);
		::m_infoTags.set(tag::TimeMode);
	}
}


Codec::~Codec() throw()
{
	delete m_codec;
}


bool
Codec::isWritable() const
{
	return m_isWritable;
}


bool
Codec::encodingFailed() const
{
	M_ASSERT(m_codec);
	return m_codec->failed();
}


Codec::Format
Codec::format() const
{
	return format::ChessBaseDOS;
}


mstl::string const&
Codec::encoding() const
{
	M_ASSERT(m_codec);
	return m_codec->encoding();
}


mstl::string const&
Codec::extension() const
{
	static mstl::string const Suffix("cbf");
	return Suffix;
}


void
Codec::Report(char const* charset)
{
	if (::sys::utf8::Codec::latin1() == charset)
		m_encoding.assign(::sys::utf8::Codec::dos());
	else if (::sys::utf8::Codec::ascii() != charset)
		m_encoding.assign(charset);
}


void
Codec::setEncoding(mstl::string const& encoding)
{
	if (m_codec == 0)
		m_codec = new ::sys::utf8::Codec(encoding);
	else
		m_codec->reset(encoding);
}


void
Codec::reset()
{
	// no action
}


void
Codec::toUtf8(mstl::string& str)
{
	m_codec->toUtf8(str);

	if (!sys::utf8::validate(str))
		m_codec->forceValidUtf8(str);
}


void
Codec::mapPlayerName(mstl::string& str)
{
	if (str.empty())
	{
		str = '?';
	}
	else
	{
		mstl::string result;
		mstl::string chunk;

		for (unsigned i = 0; i < str.size(); ++i)
		{
			piece::Type pt = piece::None;

			switch (Byte(str[i]))
			{
				case 0xa2: pt = piece::King;   break;
				case 0xa3: pt = piece::Queen;  break;
				case 0xa4: pt = piece::Knight; break;
				case 0xa5: pt = piece::Bishop; break;
				case 0xa6: pt = piece::Rook;   break;
				case 0xa7: pt = piece::Pawn;   break;
			}

			if (pt != piece::None)
			{
				if (!chunk.empty())
				{
					toUtf8(chunk);
					result.append(chunk);
					chunk.clear();
				}
				result.append(piece::utf8::asString(pt));
			}
			else
			{
				chunk.append(str[i]);
			}
		}

		if (!chunk.empty())
		{
			toUtf8(chunk);
			result.append(chunk);
		}

		str.swap(result);
	}
}


tag::TagSet
Codec::tagFilter(Section, TagSet const&) const
{
	return m_infoTags;
}


void
Codec::close()
{
	if (m_gameStream.is_open())
		m_gameStream.close();
	if (m_gameOutputStream.is_open())
		m_gameOutputStream.close();
	if (m_indexOutputStream.is_open())
		m_indexOutputStream.close();
}


void
Codec::doOpen(	mstl::string const& rootname,
					mstl::string const& originalSuffix,
					mstl::string const& encoding,
					util::Progress& progress)
{
	M_ASSERT(originalSuffix == "cbf" || originalSuffix == "CBF");

	ProgressWatcher watcher(progress, 0);

	setEncoding(encoding);
	setVariant(variant::Normal);

	mstl::string gameFilename(rootname + "." + originalSuffix);
	mstl::string indexFilename(rootname + (::isupper(originalSuffix[0]) ? ".CBI" : ".cbi"));

	checkPermissions(gameFilename);
	openFile(m_gameStream, gameFilename, Readonly);

	if (!m_codec->hasEncoding())
	{
		preloadIndexData(indexFilename, progress);
		DataEnd();

		if (m_encoding == sys::utf8::Codec::automatic())
			m_encoding = sys::utf8::Codec::dos(); // cannot be Latin-1
		m_codec->reset(m_encoding);
		useEncoding(m_encoding);
	}

	progress.message("read-init");
	readIndexData(indexFilename, progress);
	namebases().setReadonly();

	namebases().setReadonly(false);
	namebases().setModified(false);
	namebases().update();
	namebases().setModified(false);
	namebases().setReadonly();
}


void
Codec::reloadNamebases(	mstl::string const& rootname,
								mstl::string const& originalSuffix,
								Progress& progress)
{
	M_ASSERT(originalSuffix == "cbf" || originalSuffix == "CBF");

	mstl::string indexFilename(rootname + (::isupper(originalSuffix[0]) ? ".CBI" : ".cbi"));

	gameInfoList().clear();

	namebases().setReadonly(false);
	namebases().clear();
	readIndexData(indexFilename, progress);
	namebases().setReadonly(true);
}


void
Codec::preloadIndexData(mstl::string const& indexFilename, util::Progress& progress)
{
	mstl::fstream strm;

	Byte record[4];

	openFile(strm, indexFilename, Readonly);
	strm.read(record, sizeof(record));

	if ((m_numGames = ByteStream::uint32(record)) > 0)
		m_numGames -= 1;

	if (m_numGames > 0)
	{
		ProgressWatcher watcher(progress, m_numGames);
		progress.message("preload-namebase");

		unsigned frequency	= progress.frequency(m_numGames, 20000);
		unsigned reportAfter	= frequency;

		for (unsigned i = 0; i < m_numGames; ++i)
		{
			if (reportAfter == i)
			{
				progress.update(i);
				reportAfter += frequency;
			}

			strm.read(record, sizeof(record));
			preloadIndexData(ByteStream::uint32(record) - (i + 2));
		}
	}

	strm.close();
}


void
Codec::preloadIndexData(unsigned offset)
{
	Byte hdr[14];
	Byte buf[126];

	if (!m_gameStream.seekg(offset, mstl::ios_base::beg))
		IO_RAISE(Game, Corrupted, "unexpected end of file");
	if (!m_gameStream.read(hdr, sizeof(hdr)))
		IO_RAISE(Game, Corrupted, "unexpected end of file");

	::xorBuffer(hdr, sizeof(hdr), 101);
	hdr[11] ^= 0x0e + (hdr[4] & 0x3f) + (hdr[5] & 0x3f);

	Byte crc1 = hdr[0]*0x25 + hdr[5] + hdr[9];
	Byte crc2 = hdr[3]*0x1ec1u*(hdr[8] + 1)*hdr[0];

	if (crc1 != hdr[13] && crc2 != hdr[13])
		IO_RAISE(Game, Corrupted, "checksum error");

	unsigned playersLen	= hdr[4] & 0x3f;
	unsigned sourceLen	= hdr[5] & 0x3f;
	unsigned totalLen		= playersLen + sourceLen;

	if (!m_gameStream.read(buf, totalLen))
		IO_RAISE(Game, Corrupted, "unexpected end of file");

	::xorBuffer(buf, totalLen, 3*totalLen);
	HandleData(reinterpret_cast<char const*>(buf), totalLen);
}


void
Codec::readIndexData(mstl::string const& indexFilename, util::Progress& progress)
{
	mstl::fstream strm;

	Byte record[4];

	openFile(strm, indexFilename, Readonly);

	if (!strm.read(record, sizeof(record)))
		IO_RAISE(Index, Corrupted, "unexpected end of file");

	if ((m_numGames = ByteStream::uint32(record)) > 0)
		m_numGames -= 1;

	uint64_t idxSize = strm.size();
	if (idxSize < sizeof(record) || uint64_t(m_numGames) > (idxSize - sizeof(record)) / sizeof(record))
		IO_RAISE(Index, Corrupted, "unexpected end of file");

	if (m_numGames > 0)
	{
		ProgressWatcher watcher(progress, m_numGames);
		progress.message("read-index");

		unsigned frequency	= progress.frequency(m_numGames, 20000);
		unsigned reportAfter	= frequency;

		GameInfoList&	infoList	= gameInfoList();
		NamebaseSite*	site		= namebases()(Namebase::Site).insertSite("?");

		m_recordLengths.resize(m_numGames);
		infoList.reserve(m_numGames);

		unsigned prevOffset = 0;
		uint64_t gameFileSize = m_gameStream.size();

		for (unsigned i = 0; i < m_numGames; ++i)
		{
			if (reportAfter == i)
			{
				progress.update(i);
				reportAfter += frequency;
			}

			if (!strm.read(record, sizeof(record)))
				IO_RAISE(Index, Corrupted, "unexpected end of file");

			unsigned offset = ByteStream::uint32(record) - (i + 2);
			if (offset > gameFileSize)
				IO_RAISE(Index, Corrupted, "corrupted game offset");
			decodeIndexData(infoList.push_back(), offset, site);

			if (i > 0)
			{
				if (offset < prevOffset)
					IO_RAISE(Index, Corrupted, "corrupted game offset");
				m_recordLengths[i - 1] = offset - prevOffset;
			}

			prevOffset = offset;
		}

		if (prevOffset > gameFileSize)
			IO_RAISE(Index, Corrupted, "corrupted game offset");
		m_recordLengths[m_numGames - 1] = unsigned(gameFileSize - prevOffset);
	}

	strm.close();

	namebases().setReadonly(false);
	namebases().setModified(false);
	namebases().update();
	namebases().setModified(false);
	namebases().setReadonly();
}


void
Codec::decodeIndexData(GameInfo& info, unsigned offset, NamebaseSite* site)
{
	M_ASSERT(site);

	Byte hdr[14];
	Byte buf[126];

	if (!m_gameStream.seekg(offset, mstl::ios_base::beg))
		IO_RAISE(Game, Corrupted, "unexpected end of file");
	if (!m_gameStream.read(hdr, sizeof(hdr)))
		IO_RAISE(Game, Corrupted, "unexpected end of file");

	::xorBuffer(hdr, sizeof(hdr), 101);
	hdr[11] ^= 0x0e + (hdr[4] & 0x3f) + (hdr[5] & 0x3f);

	Byte crc1 = hdr[0]*0x25 + hdr[5] + hdr[9];
	Byte crc2 = hdr[3]*0x1ec1u*(hdr[8] + 1)*hdr[0];

	if (crc1 != hdr[13] && crc2 != hdr[13])
		IO_RAISE(Game, Corrupted, "checksum error");

	if (hdr[0] != 127)
		info.m_dateYear = Date::encodeYearTo10Bits(1900 + char(hdr[0]));

	switch (hdr[1])
	{
		case 0:	info.m_result = result::Black; break;
		case 1:	info.m_result = result::Draw; break;
		case 2:	info.m_result = result::White; break;
		default:	info.m_result = result::Unknown; break;
	}

	info.m_plyCount = hdr[12] << 1; // TODO: count exact number

	if (hdr[8])
	{
		info.m_pd[color::White].elo = 1600 + 5*hdr[8];
		info.m_pd[color::White].ratingType = rating::Elo;
	}
	if (hdr[9])
	{
		info.m_pd[color::Black].elo = 1600 + 5*hdr[9];
		info.m_pd[color::Black].ratingType = rating::Elo;
	}

	if (hdr[10] & 0x01)
	{
		info.m_setup = true;
	}
	else if (hdr[10] & 0x3e)
	{
		int code		= ((hdr[10] & 0x3e) >> 1) | ((hdr[4] & 0xc0) >> 1) | ((hdr[5] & 0xc0) << 1);
		int letter	= (code - 1)/100 + 'A';
		int number	= (code - 1) % 100;

		if ('A' <= letter && letter <= 'E' && number <= 99)
		{
			Eco eco;
			eco.setup(letter, number);
			info.m_eco = eco.code();
		}
	}

	unsigned playersLen	= hdr[4] & 0x3f;
	unsigned sourceLen	= hdr[5] & 0x3f;
	unsigned totalLen		= playersLen + sourceLen;
	unsigned round			= 0;
	unsigned subround		= 0;

	if (!m_gameStream.read(buf, totalLen))
		IO_RAISE(Game, Corrupted, "unexpected end of file");

	::xorBuffer(buf, totalLen, 3*totalLen);

	char const* playerStr	= reinterpret_cast<char const*>(buf);
	char const* eventStr		= playerStr + playersLen;

	mstl::string players(playerStr, playerStr + playersLen);
	mstl::string source(eventStr, eventStr + sourceLen);

	toUtf8(source);

	if (::extractRoundNumber(source, round, subround))
	{
		info.m_round = round;
		info.m_subround = subround;
	}

#if 0
	mstl::string annotator;
	if (::extractAnnotator(source, annotator))
		info.m_annotator = namebases()(Namebase::Annotator).insert(annotator);
#endif

	mstl::string player[2];

	char const* delim = ::strchr(players, '-');

	if (delim == 0)
	{
		player[color::White].assign(players, playersLen);
	}
	else
	{
		player[color::White].assign(players, delim);
		player[color::Black].assign(delim + 1, playersLen - (delim + 1 - players.begin()));
	}

	player[color::White].trim();
	player[color::Black].trim();

	for (unsigned i = 0; i < 2; ++i)
	{
		color::ID		color		= i ? color::Black : color::White;
		country::Code	country	= country::Unknown;
		title::ID		title		= title::None;
		species::ID		type		= species::Unspecified;
		sex::ID			sex		= sex::Unspecified;
		mstl::string	value;

		while (Reader::Tag tag = Reader::extractPlayerData(player[i], value))
		{
			switch (tag)
			{
				case Reader::Elo:			break; // cannot be used
				case Reader::Country:	country = country::fromString(value); break;
				case Reader::Human:		type = species::Human; break;
				case Reader::Program:	type = species::Program; break;
				case Reader::None:		break;

				case Reader::Title:
					title = title::fromString(value);
					type = species::Human;
					break;

				case Reader::Sex:
					sex = sex::fromChar(*value);
					type = species::Human;
					break;
			}
		}

		mapPlayerName(player[i]);

		NamebasePlayer* p = namebases()(Namebase::Player).
			insertPlayer(player[i], country, title, type, sex, 0, mstl::mul2(m_numGames));

		(info.m_player[color] = p)->incrRef();
	}

	if (source.empty())
		source.assign("?", 1);

	country::Code	country	= Reader::extractCountryFromSite(source);
	event::Mode		mode		= Reader::getEventMode(source, source);

	(info.m_event = namebases()(Namebase::Event).insertEvent(source, site))->incrRef();

	switch (int(mode))
	{
		case event::PaperMail:
		case event::Email:
			info.m_event->setTimeMode_(time::Corr);
			break;
	}

	info.m_event->setEventMode_(mode);
	info.m_event->setCountry_(country);
	info.m_gameOffset = offset;
}


void
Codec::prepareDecoding(GameInfo const& info, unsigned gameIndex, ByteStream& strm)
{
	strm.setup(m_buffer, sizeof(m_buffer));
	strm.reserve(m_recordLengths[gameIndex]);
	strm.provide(m_recordLengths[gameIndex]);

	Byte* hdr = strm.base();

	if (!m_gameStream.seek_and_read(	info.gameOffset(),
												mstl::ios_base::beg,
												hdr,
												m_recordLengths[gameIndex]))
	{
		IO_RAISE(Game, Corrupted, "unexpected end of file");
	}

	::xorBuffer(hdr, 14, 101);
	hdr[11] ^= 0x0e + (hdr[4] & 0x3f) + (hdr[5] & 0x3f);

	Byte crc1 = hdr[0]*0x25 + hdr[5] + hdr[9];
	Byte crc2 = hdr[3]*0x1ec1u*(hdr[8] + 1)*hdr[0];

	if (crc1 != hdr[13] && crc2 != hdr[13])
		IO_RAISE(Game, Corrupted, "checksum error");
}


unsigned
Codec::doDecoding(::util::BlockFileReader* reader, // not used
						GameInfo const& info,
						uint16_t* line,
						unsigned length,
						Board& startBoard,
						bool useStartBoard)
{
	Byte hdr[14];

	if (!m_gameStream.seek_and_read(info.gameOffset(), mstl::ios_base::beg, hdr, sizeof(hdr)))
		return 0;

	::xorBuffer(hdr, sizeof(hdr), 101);
	hdr[11] ^= 0x0e + (hdr[4] & 0x3f) + (hdr[5] & 0x3f);

	Byte crc1 = hdr[0]*0x25 + hdr[5] + hdr[9];
	Byte crc2 = hdr[3]*0x1ec1u*(hdr[8] + 1)*hdr[0];
	if (crc1 != hdr[13] && crc2 != hdr[13])
		return 0;

	unsigned playersLen = hdr[4] & 0x3f;
	unsigned sourceLen  = hdr[5] & 0x3f;
	unsigned moveLen    = (unsigned(hdr[2]) << 8) + hdr[3];
	unsigned textLen    = (unsigned(hdr[6]) << 8) + hdr[7];
	unsigned endPos     = 14 + playersLen + sourceLen + moveLen
								 + (textLen > 0 ? textLen - 1 : 0)
								 + ((hdr[10] & 1) ? 33 : 0);

	if (uint64_t(info.gameOffset()) + endPos > m_gameStream.size())
		return 0;

	ByteStream bstrm;
	bstrm.reserve(endPos);
	bstrm.provide(endPos);

	if (!m_gameStream.seek_and_read(info.gameOffset(), mstl::ios_base::beg, bstrm.base(), endPos))
		return 0;

	::memcpy(bstrm.base(), hdr, sizeof(hdr));
	return Decoder(bstrm, *m_codec).doDecoding(line, length, startBoard, useStartBoard);
}


void
Codec::doDecoding(GameData& data, GameInfo& info, unsigned gameIndex, mstl::string*)
{
	ByteStream bstrm;
	prepareDecoding(info, gameIndex, bstrm);
	Decoder decoder(bstrm, *m_codec);
	decoder.doDecoding(data);
}


save::State
Codec::doDecoding(Consumer& consumer, TagSet& tags, GameInfo const& info, unsigned gameIndex)
{
	ByteStream bstrm;
	prepareDecoding(info, gameIndex, bstrm);
	Decoder decoder(bstrm, *m_codec);
	return decoder.doDecoding(consumer, tags);
}


bool
Codec::getAttributes(mstl::string const& filename,
							int& numGames,
							db::type::ID& type,
							mstl::string* description)
{
	M_REQUIRE(util::misc::file::suffix(filename) == "cbf" || util::misc::file::suffix(filename) == "CBF");

	mstl::string fname(util::misc::file::rootname(filename));
	fname.append(::isupper(filename.back()) ? ".CBI" : ".cbi");

	mstl::fstream strm(sys::file::internalName(fname), mstl::ios_base::in | mstl::ios_base::binary);

	if (!strm)
		return false;

	Byte record[4];

	if (!strm.read(record, sizeof(record)))
		return false;

	if ((numGames = ByteStream::uint32(record)) > 0)
		numGames -= 1;

	strm.close();
	return true;
}


void
Codec::getSuffixes(mstl::string const&, StringList& result)
{
	result.push_back("cbf");
	result.push_back("cbi");
	result.push_back("cko");
	result.push_back("cpo");
}


void
Codec::reloadDescription(mstl::string const& rootname)
{
	// no action
}


// ============================================================================
// WRITE SUPPORT IMPLEMENTATION
// ============================================================================

void
Codec::doOpen(mstl::string const& encoding)
{
	setEncoding(encoding);
	setVariant(variant::Normal);
	m_isWritable = true;
}


void
Codec::doOpen(mstl::string const& rootname, mstl::string const& encoding)
{
	setEncoding(encoding);
	setVariant(variant::Normal);
	m_rootname = rootname;
	m_isWritable = true;
	m_nextOffset = 0;
	m_numGames = 0;
	m_recordLengths.clear();

	mstl::string gameFilename(rootname + "." + extension());
	mstl::string indexFilename(rootname + ".cbi");

	// Open game file for writing (create/truncate)
	m_gameOutputStream.open(sys::file::internalName(gameFilename),
		mstl::ios_base::out | mstl::ios_base::binary | mstl::ios_base::trunc);
	if (!m_gameOutputStream)
		IO_RAISE(Game, Open_Failed, "cannot create game file");

	// Index file is created by writeIndexData() during save()
}


unsigned
Codec::putGame(util::ByteStream const& strm)
{
	unsigned const length = strm.size();
	unsigned const prevOffset = m_nextOffset;

	if (!m_gameOutputStream.write(strm.data(), length))
		IO_RAISE(Game, Write_Failed, "failed to write game data");

	m_recordLengths.push_back(length);
	m_nextOffset += length;
	m_numGames++;

	return prevOffset;
}


unsigned
Codec::putGame(util::ByteStream const& strm, unsigned, unsigned)
{
	return putGame(strm);
}


void
Codec::writeIndexEntry(GameInfo const&, unsigned, util::ByteStream&)
{
	// CBF index entry format (4 bytes per game):
	// - 4-byte little-endian offset to game record
	// This is handled in writeIndexData
}


void
Codec::writeIndexData(mstl::string const& rootname, util::Progress& progress)
{
	mstl::string indexFilename(rootname + ".cbi");
	mstl::ofstream strm(sys::file::internalName(indexFilename),
		mstl::ios_base::out | mstl::ios_base::binary | mstl::ios_base::trunc);

	if (!strm)
		IO_RAISE(Index, Write_Failed, "cannot create index file");

	// Write header: number of games + 1 (little-endian)
	Byte header[4];
	header[0] = (m_numGames + 1) & 0xFF;
	header[1] = ((m_numGames + 1) >> 8) & 0xFF;
	header[2] = ((m_numGames + 1) >> 16) & 0xFF;
	header[3] = ((m_numGames + 1) >> 24) & 0xFF;
	strm.write(reinterpret_cast<char const*>(header), sizeof(header));

	// Write index entries (4 bytes per game)
	unsigned offset = 0;
	for (unsigned i = 0; i < m_numGames; ++i)
	{
		Byte record[4];
		unsigned value = offset + i + 2;
		record[0] = value & 0xFF;
		record[1] = (value >> 8) & 0xFF;
		record[2] = (value >> 16) & 0xFF;
		record[3] = (value >> 24) & 0xFF;
		strm.write(reinterpret_cast<char const*>(record), sizeof(record));
		offset += m_recordLengths[i];
	}
}


void
Codec::writeNamebases(mstl::ostream&, util::Progress& progress)
{
	// CBF stores namebase data inline in each game record
	// No separate namebase files needed
	progress.message("write-namebases");
}


void
Codec::writePlayerData(mstl::string const&, util::Progress&)
{
	// Player data is embedded in game records
}


void
Codec::writeTournamentData(mstl::string const&, util::Progress&)
{
	// Tournament data is embedded in game records
}


void
Codec::writeAnnotatorData(mstl::string const&, util::Progress&)
{
	// Annotator data is embedded in game records
}


void
Codec::writeSourceData(mstl::string const&, util::Progress&)
{
	// Source data is embedded in game records
}


void
Codec::writeTeamData(mstl::string const&, util::Progress&)
{
	// Team data is embedded in game records
}


void
Codec::writeIniData(mstl::string const&)
{
	// CBF does not use INI files
}


void
Codec::save(mstl::string const& rootname, unsigned start, util::Progress& progress)
{
	// Write index data
	writeIndexData(rootname, progress);

	// Namebases are embedded in game records for CBF
	// Nothing additional to write
}

// vi:set ts=3 sw=3:
