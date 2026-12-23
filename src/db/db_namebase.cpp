// ======================================================================
// Author : $Author$
// Version: $Revision: 1497 $
// Date   : $Date: 2018-07-08 09:09:06 -0400 (Sun, 08 Jul 2018) $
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
// Copyright: (C) 2009-2018 Gregor Cramer
// Modified for Chesswiz, 2026; see docs/UPSTREAM.md
// ======================================================================

// ======================================================================
// This program is free software; you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation; either version 2 of the License, or
// (at your option) any later version.
// ======================================================================

#include "db_namebase.h"
#include "db_player.h"
#include "db_site.h"

#include "sys_utf8.h"
#include "sys_utf8_codec.h"

#include "m_algorithm.h"
#include "m_utility.h"
#include "m_cast.h"
#include "m_assert.h"

#include <algorithm>
#include <stdint.h>
#include <string.h>
#include <ctype.h>

using namespace db;


static unsigned const HashThreshold = 64;


inline static uint64_t
hashBytes(char const* s, unsigned len)
{
	uint64_t h = 14695981039346656037ULL;
	for (unsigned i = 0; i < len; ++i)
	{
		h ^= static_cast<unsigned char>(s[i]);
		h *= 1099511628211ULL;
	}
	return h;
}


inline static uint64_t
hashMix(uint64_t h, uint64_t v)
{
	h ^= v;
	h *= 1099511628211ULL;
	return h;
}


inline static uint64_t
hashName(mstl::string const& s)
{
	return hashBytes(s.c_str(), s.size());
}


inline static uint64_t
hashKey(NamebaseSite::Key const& k)
{
	return hashMix(hashName(k.name), uint64_t(k.value));
}


inline static uint64_t
hashKey(NamebaseEvent::Key const& k)
{
	return hashMix(hashMix(hashName(k.name), uint64_t(k.value.m_key)), uintptr_t(k.value.m_site));
}


inline static uint64_t
hashKey(NamebasePlayer::Key const& k)
{
	uint32_t fid = k.value.m_fideIdFlag ? k.fideID : 0u;
	return hashMix(hashMix(hashName(k.name), uint64_t(k.value.m_key & NamebasePlayer::SortMask)), uint64_t(fid));
}


template <typename EntryT, typename KeyT>
inline static EntryT*
findInHash(mstl::vector<Namebase::Entry*> const& table, KeyT const& key, uint64_t h)
{
	unsigned mask = table.size() - 1;
	unsigned slot = unsigned(h) & mask;
	while (Namebase::Entry* e = table[slot])
	{
		if (*static_cast<EntryT const*>(e) == key)
			return static_cast<EntryT*>(e);
		slot = (slot + 1) & mask;
	}
	return nullptr;
}


static bool
isPrefix(mstl::string const& s, mstl::string const& t)
{
	if (s.size() > t.size())
		return false;

	for (unsigned i = 0; i < s.size(); ++i)
	{
		if (s[i] != t[i])
			return false;
	}

	return true;
}


namespace db {

inline bool operator< (Namebase::Entry* lhs, mstl::string const& rhs) { return *lhs <  rhs; }
inline bool operator> (Namebase::Entry* lhs, mstl::string const& rhs) { return *lhs >  rhs; }
inline bool operator==(Namebase::Entry* lhs, mstl::string const& rhs) { return *lhs == rhs; }


inline
bool
operator<(Namebase::Entry* lhs, NamebaseSite::Key const& rhs)
{
	return static_cast<NamebaseSite const&>(*lhs) < rhs;
}


inline
bool
operator<(Namebase::Entry* lhs, NamebaseEvent::Key const& rhs)
{
	return static_cast<NamebaseEvent const&>(*lhs) < rhs;
}


inline
bool
operator<(Namebase::Entry* lhs, NamebasePlayer::Key const& rhs)
{
	return static_cast<NamebasePlayer const&>(*lhs) < rhs;
}

} // namespace db


template <typename T>
static int
compare(void const* lhs, void const* rhs)
{
	return *static_cast<T const*>(rhs) < *static_cast<T const*>(lhs);
}


Namebase::Namebase(Type type)
	:m_type(type)
	,m_maxFreq(0)
	,m_nextId(0)
	,m_maxUsage(0)
	,m_used(0)
	,m_hashCount(0)
	,m_unsorted(false)
	,m_isConsistent(true)
	,m_isPrepared(false)
//	,m_freeSetIsEmpty(true)
	,m_isModified(false)
	,m_isOriginal(true)
	,m_isReadonly(false)
	,m_emptyAnnotator(type == Annotator ? new Entry() : nullptr)
	,m_emptySite(type == Site ? new SiteEntry() : nullptr)
	,m_stringAllocator(32768)
	,m_stringAllocator2(nullptr)
	,m_stringAllocator3(nullptr)
{
	static_assert(int(Player)		== int(table::Players),		"invalid enum");
	static_assert(int(Event)		== int(table::Events),		"invalid enum");
	static_assert(int(Site)			== int(table::Sites),		"invalid enum");
	static_assert(int(Annotator)	== int(table::Annotators),	"invalid enum");

	switch (type)
	{
		case Site:		m_siteAllocator = new SiteAllocator(1000*sizeof(SiteEntry)); break;
		case Event:		m_eventAllocator = new EventAllocator(1000*sizeof(EventEntry)); break;
		case Player:	m_playerAllocator = new PlayerAllocator(2000*sizeof(PlayerEntry)); break;
		default:			m_entryAllocator = new EntryAllocator(1000*sizeof(NamebaseEntry));  break;
	}
}


Namebase::~Namebase() throw()
{
	beforeClear();

	switch (m_type)
	{
		case Site:		delete m_siteAllocator; break;
		case Event:		delete m_eventAllocator; break;
		case Player:	delete m_playerAllocator; break;
		default:			delete m_entryAllocator; break;
	}

	delete m_stringAllocator2;
	delete m_stringAllocator3;
	delete m_emptyAnnotator;
	delete m_emptySite;
}


void
Namebase::beforeClear()
{
	if (m_type == Player)
	{
		for (unsigned i = 0; i < m_list.size(); ++i)
		{
			PlayerEntry* entry = mstl::safe_cast_ptr<PlayerEntry>(m_list[i]);

			if (db::Player* p = entry->m_player)
				p->decrRef(entry->frequency());
		}
	}
}


uint64_t
Namebase::hashEntry(Entry const* e) const
{
	switch (m_type)
	{
		case Site:
			return hashMix(hashName(e->name()), uint64_t(static_cast<SiteEntry const*>(e)->m_value));

		case Event:
		{
			EventEntry const* ev = static_cast<EventEntry const*>(e);
			return hashMix(hashMix(hashName(ev->name()), uint64_t(ev->m_value.m_key)), uintptr_t(ev->m_value.m_site));
		}

		case Player:
		{
			PlayerEntry const* pe = static_cast<PlayerEntry const*>(e);
			uint32_t fid = (pe->m_fideIdFlag && pe->m_player) ? pe->m_player->fideID() : 0u;
			return hashMix(hashMix(hashName(pe->name()), uint64_t(pe->m_value & NamebasePlayer::SortMask)), uint64_t(fid));
		}

		case Annotator:
		case Round:
			return hashName(e->name());
	}

	return hashName(e->name());
}


void
Namebase::rehashHash(unsigned newCap) const
{
	List next(newCap, static_cast<Entry*>(nullptr));
	unsigned mask = newCap - 1;

	for (unsigned i = 0; i < m_hash.size(); ++i)
	{
		if (Entry* e = m_hash[i])
		{
			unsigned slot = unsigned(hashEntry(e)) & mask;
			while (next[slot])
				slot = (slot + 1) & mask;
			next[slot] = e;
		}
	}

	m_hash.swap(next);
}


void
Namebase::buildHash() const
{
	unsigned cap = 256;
	unsigned need = m_list.size() * 2 + 16;
	while (cap < need)
		cap <<= 1;

	m_hash.clear();
	m_hash.resize(cap, static_cast<Entry*>(nullptr));
	m_hashCount = 0;
	unsigned mask = cap - 1;

	for (unsigned i = 0; i < m_list.size(); ++i)
	{
		Entry* e = m_list[i];
		unsigned slot = unsigned(hashEntry(e)) & mask;
		while (m_hash[slot])
			slot = (slot + 1) & mask;
		m_hash[slot] = e;
		++m_hashCount;
	}
}


void
Namebase::hashInsert(Entry* entry) const
{
	if (m_hash.empty())
		buildHash();

	if ((m_hashCount + 1) * 2 >= m_hash.size())
		rehashHash(m_hash.size() << 1);

	unsigned mask = m_hash.size() - 1;
	unsigned slot = unsigned(hashEntry(entry)) & mask;
	while (m_hash[slot])
		slot = (slot + 1) & mask;
	m_hash[slot] = entry;
	++m_hashCount;
}


void
Namebase::clearHash() const
{
	if (!m_hash.empty())
	{
		List empty;
		m_hash.swap(empty);
		m_hashCount = 0;
	}
}


void
Namebase::doSort() const
{
	if (!m_unsorted)
		return;

	Entry** first = m_list.data();
	Entry** last = first + m_list.size();

	switch (m_type)
	{
		case Player:
			std::sort(first, last,
				[](Entry const* a, Entry const* b) {
					return *static_cast<PlayerEntry const*>(a) < *static_cast<PlayerEntry const*>(b);
				});
			break;

		case Site:
			std::sort(first, last,
				[](Entry const* a, Entry const* b) {
					return *static_cast<SiteEntry const*>(a) < *static_cast<SiteEntry const*>(b);
				});
			break;

		case Event:
			std::sort(first, last,
				[](Entry const* a, Entry const* b) {
					return *static_cast<EventEntry const*>(a) < *static_cast<EventEntry const*>(b);
				});
			break;

		case Annotator:
		case Round:
			std::sort(first, last,
				[](Entry const* a, Entry const* b) {
					return *a < *b;
				});
			break;
	}

	m_unsorted = false;
}


unsigned
Namebase::linkPlayerVariants(mstl::vector<unsigned>* ambiguous)
{
	ensureSorted();
	M_REQUIRE(type() == Player);

	unsigned linked = 0;

	for (unsigned i = 0; i < m_list.size(); ++i)
	{
		PlayerEntry* entry = mstl::safe_cast_ptr<PlayerEntry>(m_list[i]);

		if (entry->m_player || entry->type() == species::Program)
			continue;

		bool unclear = false;
		db::Player* p = db::Player::findVariant(entry->name(), entry->federation(), entry->sex(),
															 entry->elo(), &unclear);
		if (p)
		{
			entry->m_player = p;
			p->incrRef(entry->frequency());
			++linked;
		}
		else if (unclear && ambiguous)
		{
			ambiguous->push_back(i);
		}
	}

	return linked;
}


bool
Namebase::linkPlayer(unsigned index, db::Player* player)
{
	ensureSorted();
	M_REQUIRE(type() == Player);
	M_REQUIRE(index < m_list.size());
	M_REQUIRE(player);

	PlayerEntry* entry = mstl::safe_cast_ptr<PlayerEntry>(m_list[index]);

	if (entry->m_player)
		return false;

	entry->m_player = player;
	player->incrRef(entry->frequency());
	return true;
}


void
Namebase::reserve(unsigned size, unsigned limit)
{
	if (size > m_list.capacity())
		m_list.reserve(mstl::min(limit, size + (size + 9)/10));
}


unsigned
Namebase::findMatches(mstl::string const& name, Matches& result, unsigned maxMatches) const
{
	ensureSorted();
	if (maxMatches == 0)
		return 0;

	unsigned n = result.size();

	maxMatches += n;

	List::const_iterator i = mstl::lower_bound(m_list.begin(), m_list.end(), name);

	if (i == m_list.end() || *i < name || !::isPrefix(name, (*i)->name()))
		return 0;

	if ((*i)->m_frequency)
		result.push_back(*(i++));

	for ( ; result.size() < maxMatches && i != m_list.end() && ::isPrefix(name, (*i)->name()); ++i)
	{
		if ((*i)->m_frequency)
			result.push_back(*i);
	}

	return result.size() - n;
}


Namebase::Entry*
Namebase::makeEntry(mstl::string const& name)
{
	M_ASSERT(type() != Event);
	M_ASSERT(type() != Player);
	M_ASSERT(name.size() <= NamebaseEntry::MaxNameLength);

	Entry* entry;

	entry = m_entryAllocator->alloc();

	char* p = alloc(name.size());
	::memcpy(p, name.c_str(), name.size() + 1);
	entry->m_name.hook(p, name.size());

	if (entry->m_name.size() > NamebaseEntry::MaxNameLength)
		entry->m_name.set_size(NamebaseEntry::MaxNameLength);

	return entry;
}


Namebase::EventEntry*
Namebase::makeEventEntry(mstl::string const& name)
{
	M_ASSERT(type() == Event);
	M_ASSERT(name.size() <= NamebaseEntry::MaxNameLength);

	EventEntry* entry;

	entry = m_eventAllocator->alloc();

	char* p = alloc(name.size());
	::memcpy(p, name.c_str(), name.size() + 1);
	entry->m_name.hook(p, name.size());

	if (entry->m_name.size() > NamebaseEntry::MaxNameLength)
		entry->m_name.set_size(NamebaseEntry::MaxNameLength);

	return entry;
}


Namebase::SiteEntry*
Namebase::makeSiteEntry(mstl::string const& name, db::Site const* site)
{
	M_ASSERT(type() == Site);
	M_ASSERT(name.size() <= NamebaseEntry::MaxNameLength);

	SiteEntry* entry;

	entry = m_siteAllocator->alloc();
	entry->m_site = site;

	char* p = alloc(name.size());
	::memcpy(p, name.c_str(), name.size() + 1);
	entry->m_name.hook(p, name.size());

	if (entry->m_name.size() > NamebaseEntry::MaxNameLength)
		entry->m_name.set_size(NamebaseEntry::MaxNameLength);

	return entry;
}


Namebase::PlayerEntry*
Namebase::makePlayerEntry(mstl::string const& name, db::Player* player)
{
	M_ASSERT(type() == Player);
	M_ASSERT(name.size() <= NamebaseEntry::MaxNameLength);

	PlayerEntry* entry = m_playerAllocator->alloc();

	entry->m_player = player;

	char* p = alloc(name.size());
	::memcpy(p, name.c_str(), name.size() + 1);
	entry->m_name.hook(p, name.size());

	if (entry->m_name.size() > NamebaseEntry::MaxNameLength)
		entry->m_name.set_size(NamebaseEntry::MaxNameLength);

	return entry;
}


Namebase::SiteEntry*
Namebase::insertSite(mstl::string const& name,
							unsigned id,
							country::Code country,
							unsigned limit)
{
	M_REQUIRE(!isReadonly());
	M_REQUIRE(this->type() == Site);
	M_REQUIRE(::sys::utf8::validate(name));
	M_REQUIRE(name.size() <= NamebaseEntry::MaxNameLength);
	M_REQUIRE(limit > 0 || isEmpty() || *entryAt(size() - 1) <= name);
//	M_REQUIRE(limit == 0 || id == InvalidId || id < limit);

	// TODO: probably we do not need the site if country is known
	db::Site const* p = Site::findSite(name);

	if (country != country::Unknown && p && !p->containsCountry(country))
		p = nullptr;

	SiteEntry* entry;

	if (limit)
	{
		NamebaseSite::Key key(name, country);

		if (!m_hash.empty() || m_list.size() >= HashThreshold)
		{
			if (m_hash.empty())
				buildHash();

			if (SiteEntry* existing = findInHash<SiteEntry>(m_hash, key, hashKey(key)))
				return existing;

			if (m_list.size() >= limit)
				return nullptr;

			entry = makeSiteEntry(name, p);
			entry->m_value = key.value;
			entry->m_id = id == InvalidId ? nextFreeId() : id;
			reserve(m_list.size() + 1, limit);
			m_list.push_back(entry);
			hashInsert(entry);
			m_unsorted = true;
			m_isConsistent = false;
			m_isModified = true;
			return entry;
		}

		List::iterator i = mstl::lower_bound(m_list.begin(), m_list.end(), key);

		if (i != m_list.end() && *static_cast<SiteEntry const*>(*i) == key)
			return static_cast<SiteEntry*>(*i);

		if (m_list.size() >= limit)
			return nullptr;

		entry = makeSiteEntry(name, p);
		entry->m_value = key.value;
		unsigned index = i - m_list.begin();
		reserve(index + 1, limit);
		m_list.insert(m_list.begin() + index, entry);

		M_ASSERT(index == 0 || *siteAt(index - 1) < *siteAt(index));
	}
	else
	{
		ensureSorted();
		clearHash();
		m_list.push_back(entry = makeSiteEntry(name, p));
		entry->m_value = country;

		M_ASSERT(size() == 1 || *siteAt(size() - 2) < *siteAt(size() - 1));
	}

	entry->m_id = id == InvalidId ? nextFreeId() : id;
	m_isConsistent = false;
	m_isModified = true;
	return entry;
}


Namebase::EventEntry*
Namebase::insertEvent(	mstl::string const& name,
								unsigned id,
								unsigned dateYear,
								unsigned dateMonth,
								unsigned dateDay,
								event::Type type,
								time::Mode timeMode,
								event::Mode eventMode,
								unsigned limit,
								NamebaseSite* site)
{
	M_REQUIRE(!isReadonly());
	M_REQUIRE(this->type() == Event);
	M_REQUIRE(site);
	M_REQUIRE(::sys::utf8::validate(name));
	M_REQUIRE(name.size() <= NamebaseEntry::MaxNameLength);
	M_REQUIRE(limit > 0 || isEmpty() || *entryAt(size() - 1) <= name);
//	M_REQUIRE(limit == 0 || id == InvalidId || id < limit);
	M_REQUIRE(Date::isValid(dateYear, dateMonth, dateDay));

	EventEntry* entry;

	if (limit)
	{
		NamebaseEvent::Key key(name, type, dateYear, dateMonth, dateDay, timeMode, eventMode, site);

		if (!m_hash.empty() || m_list.size() >= HashThreshold)
		{
			if (m_hash.empty())
				buildHash();

			if (EventEntry* existing = findInHash<EventEntry>(m_hash, key, hashKey(key)))
				return existing;

			if (m_list.size() >= limit)
				return nullptr;

			entry = makeEventEntry(name);
			entry->m_value = key.value;
			entry->m_id = id == InvalidId ? nextFreeId() : id;
			reserve(m_list.size() + 1, limit);
			m_list.push_back(entry);
			hashInsert(entry);
			m_unsorted = true;
			m_isConsistent = false;
			m_isModified = true;
			return entry;
		}

		List::iterator i = mstl::lower_bound(m_list.begin(), m_list.end(), key);

		if (i != m_list.end() && *static_cast<EventEntry const*>(*i) == key)
			return static_cast<EventEntry*>(*i);

		if (m_list.size() >= limit)
			return nullptr;

		entry = makeEventEntry(name);
		entry->m_value = key.value;
		unsigned index = i - m_list.begin();
		reserve(index + 1, limit);
		m_list.insert(m_list.begin() + index, entry);

		M_ASSERT(index == 0 || *eventAt(index - 1) < *eventAt(index));
	}
	else
	{
		ensureSorted();
		clearHash();
		m_list.push_back(entry = makeEventEntry(name));

		entry->m_value.m_dateYear = Date::encodeYearTo10Bits(dateYear);
		entry->m_value.m_dateMonth = dateMonth;
		entry->m_value.m_dateDay = dateDay;
		entry->m_value.m_type = type;
		entry->m_value.m_timeMode = timeMode;
		entry->m_value.m_eventMode = eventMode;
		entry->m_value.m_site = site;

#ifdef SCI_NAMEBASE_FIX
		{
			unsigned i = size() - 1;

			while (i > 0 && *eventAt(i) < *eventAt(i - 1))
			{
				mstl::swap(m_list[i], m_list[i - 1]);
				--i;
			}
		}
#endif

		M_ASSERT(size() == 1 || *eventAt(size() - 2) < *eventAt(size() - 1));
	}

	entry->m_id = id == InvalidId ? nextFreeId() : id;
	m_isConsistent = false;
	m_isModified = true;
	return entry;
}


Namebase::PlayerEntry*
Namebase::insertPlayer(	mstl::string const& name,
								unsigned id,
								country::Code federation,
								title::ID title,
								species::ID type,
								sex::ID sex,
								uint32_t fideID,
								unsigned limit)
{
	M_REQUIRE(!isReadonly());
	M_REQUIRE(this->type() == Player);
	M_REQUIRE(::sys::utf8::validate(name));
	M_REQUIRE(name.size() <= NamebaseEntry::MaxNameLength);
	M_REQUIRE(limit > 0 || isEmpty() || *entryAt(size() - 1) <= name);
//	M_REQUIRE(limit == 0 || id == InvalidId || id < limit);

	bool federationFlag	= true;
	bool titleFlag			= true;
	bool typeFlag			= true;
	bool sexFlag			= true;
	bool fideIdFlag		= fideID != 0;

	species::ID myType = type;

	db::Player* p;

	if (fideIdFlag)
	{
		p = Player::findFidePlayer(fideID);

		if (!p)
		{
			p = Player::insertPlayer(fideID, name);
		}
#if 0
		else
		{
			type = species::Unspecified;
			sex = sex::Unspecified;

			if (title == title::best(p->titles()))
				title = title::None;
			if (federation == p->federation())
				federation = country::Unknown;
		}
#endif
	}
	else
	{
		// TODO: strip prefix "Comp " for player search (used by ChessBase)
		p = Player::findPlayer(name, federation, sex);

		if (!p)
		{
			if (myType == species::Program)
			{
				mstl::string shortName;
				sys::utf8::Codec::makeShortName(name, shortName);
				p = Player::findEngine(shortName);
			}
			else if (name.find(',') == mstl::string::npos)
			{
				mstl::string shortName;

				sys::utf8::Codec::makeShortName(name, shortName);

				if ((p = Player::findEngine(shortName)) && myType == species::Unspecified && !p->isUnique())
				{
					char const *p = name.c_str() + shortName.size();

					while (*p == '-' || *p == '_' || *p == '.' || ::isspace(*p))
						++p;

					while (::isdigit(*p) || islower(*p))
						++p;

					if (*p == '\0')
						myType = species::Program;
				}
			}
			else if (myType == species::Unspecified)
			{
				myType = species::Human;
				typeFlag = false;
			}
		}
		else if (myType == species::Unspecified && name.find(',') != mstl::string::npos)
		{
			myType = species::Human;
			typeFlag = false;
		}
	}

	if (p)
	{
		if (myType == species::Unspecified ? p->isUnique() : myType == p->type())
		{
			if (federation == country::Unknown)
				federationFlag = false;

			if (title == title::None)
				titleFlag = false;

			if (myType == species::Unspecified)
				typeFlag = false;

			if (sex == sex::Unspecified)
				sexFlag = false;
		}
		else
		{
			// e.g. the FIDE ID of a human, but the entry is declared as a program
			p = nullptr;
			fideID = 0;
			fideIdFlag = false;
		}
	}

	PlayerEntry* entry;

	if (limit)
	{
		NamebasePlayer::Key key(name, fideID, federation, title, type, sex,
										fideIdFlag, federationFlag, titleFlag, typeFlag, sexFlag);

		if (!m_hash.empty() || m_list.size() >= HashThreshold)
		{
			if (m_hash.empty())
				buildHash();

			if (PlayerEntry* existing = findInHash<PlayerEntry>(m_hash, key, hashKey(key)))
				return existing;

			if (m_list.size() >= limit)
				return nullptr;

			entry = makePlayerEntry(name, p);
			entry->m_id = id == InvalidId ? nextFreeId() : id;
			entry->m_federation = federation;
			entry->m_title = title;
			entry->m_species = type;
			entry->m_sex = sex;
			entry->m_federationFlag = federationFlag;
			entry->m_titleFlag = titleFlag;
			entry->m_speciesFlag = typeFlag;
			entry->m_sexFlag = sexFlag;
			entry->m_fideIdFlag = fideIdFlag;
			reserve(m_list.size() + 1, limit);
			m_list.push_back(entry);
			hashInsert(entry);
			m_unsorted = true;
			m_isConsistent = false;
			m_isModified = true;
			return entry;
		}

		List::iterator i = mstl::lower_bound(m_list.begin(), m_list.end(), key);

		if (i != m_list.end() && *static_cast<PlayerEntry const*>(*i) == key)
			return static_cast<PlayerEntry*>(*i);

		if (m_list.size() >= limit)
			return nullptr;

		entry = makePlayerEntry(name, p);
		unsigned index = i - m_list.begin();
		reserve(index + 1, limit);
		m_list.insert(m_list.begin() + index, entry);
	}
	else
	{
		ensureSorted();
		clearHash();
		m_list.push_back(entry = makePlayerEntry(name, p));
	}

	entry->m_id = id == InvalidId ? nextFreeId() : id;
	entry->m_federation = federation;
	entry->m_title = title;
	entry->m_species = type;
	entry->m_sex = sex;
	entry->m_federationFlag = federationFlag;
	entry->m_titleFlag = titleFlag;
	entry->m_speciesFlag = typeFlag;
	entry->m_sexFlag = sexFlag;
	entry->m_fideIdFlag = fideIdFlag;

#ifdef SCI_NAMEBASE_FIX
	if (!limit)
	{
		unsigned i = size() - 1;

		if (i > 0 && *playerAt(i) == *playerAt(i - 1))
		{
			if (playerAt(i)->fideID())
				playerAt(i)->clearFideID();
			else
				playerAt(i - 1)->clearFideID();

			M_ASSERT(!(*playerAt(i) == *playerAt(i - 1)));
		}

		while (i > 0 && *playerAt(i) < *playerAt(i - 1))
		{
			mstl::swap(m_list[i], m_list[i - 1]);
			--i;
		}
	}
#endif

	M_ASSERT(size() == 1 || *playerAt(size() - 2) < *playerAt(size() - 1));

	m_isConsistent = false;
	m_isModified = true;
	return entry;
}


Namebase::Entry*
Namebase::insert(mstl::string const& name, unsigned id, unsigned limit)
{
	M_REQUIRE(!isReadonly());
	M_REQUIRE(this->type() != Site);
	M_REQUIRE(this->type() != Event);
	M_REQUIRE(this->type() != Player);
	M_REQUIRE(::sys::utf8::validate(name));
	M_REQUIRE(name.size() <= NamebaseEntry::MaxNameLength);
//	M_REQUIRE(limit == 0 || id == InvalidId || id < limit);

	if (!m_hash.empty() || m_list.size() >= HashThreshold)
	{
		if (m_hash.empty())
			buildHash();

		if (Entry* existing = findInHash<Entry>(m_hash, name, hashName(name)))
			return existing;

		if (limit <= m_list.size())
			return nullptr;

		Entry* entry = makeEntry(name);
		entry->m_id = id == InvalidId ? nextFreeId() : id;
		reserve(m_list.size() + 1, limit);
		m_list.push_back(entry);
		hashInsert(entry);
		m_unsorted = true;
		m_isConsistent = false;
		m_isModified = true;
		return entry;
	}

	List::iterator i = mstl::lower_bound(m_list.begin(), m_list.end(), name);

	if (i != m_list.end() && *i == name)
		return *i;

	if (limit <= m_list.size())
		return nullptr;

	Entry* entry = makeEntry(name);

	unsigned index = i - m_list.begin();
	reserve(index + 1, limit);
	m_list.insert(m_list.begin() + index, entry);

	M_ASSERT(size() == 1 || *this->entryAt(size() - 2) < *this->entryAt(size() - 1));

	entry->m_id = id == InvalidId ? nextFreeId() : id;
	m_isConsistent = false;
	m_isModified = true;
	return entry;
}


Namebase::Entry const*
Namebase::append(mstl::string const& name, unsigned id)
{
	ensureSorted();
	clearHash();
	M_REQUIRE(!isReadonly());
	M_REQUIRE(this->type() != Site);
	M_REQUIRE(this->type() != Event);
	M_REQUIRE(this->type() != Player);
	M_REQUIRE(::sys::utf8::validate(name));
	M_REQUIRE(name.size() <= NamebaseEntry::MaxNameLength);
	M_REQUIRE(isEmpty() || *entryAt(size() - 1) < name);
	M_ASSERT(id != InvalidId);

	Entry* entry = makeEntry(name);

	m_list.push_back(entry);
	m_isConsistent = false;
	m_isModified = true;
	entry->m_id = id;
	return entry;
}


int
Namebase::findPlayerIndex(	mstl::string const& name,
									uint32_t fideID,
									country::Code country,
									title::ID title,
									species::ID type,
									sex::ID sex) const
{
	ensureSorted();
	M_REQUIRE(this->type() == Player);

	NamebasePlayer::Key key(name,
									fideID,
									country,
									title,
									type,
									sex,
									fideID != 0,
									country != country::Unknown,
									title != title::None,
									type != species::Unspecified,
									sex != sex::Unspecified);

	List::const_iterator i = mstl::lower_bound(m_list.begin(), m_list.end(), key);

	if (i != m_list.end() && (*i)->frequency() > 0 && *static_cast<PlayerEntry const*>(*i) == key)
		return i - m_list.begin();

	return -1;
}


int
Namebase::findEventIndex(	mstl::string const& name,
									Date const& date,
									event::Type type,
									time::Mode timeMode,
									event::Mode eventMode,
									NamebaseSite const* site) const
{
	ensureSorted();
	M_REQUIRE(this->type() == Event);
	M_REQUIRE(site);

	NamebaseEvent::Key key(name, type, date, timeMode, eventMode, const_cast<NamebaseSite*>(site));

	List::const_iterator i = mstl::lower_bound(m_list.begin(), m_list.end(), key);

	if (i != m_list.end() && (*i)->frequency() > 0 && *static_cast<EventEntry const*>(*i) == key)
		return i - m_list.begin();

	return -1;
}


int
Namebase::findSiteIndex(mstl::string const& name, country::Code country) const
{
	ensureSorted();
	M_REQUIRE(this->type() == Site);

	NamebaseSite::Key key(name, country);

	List::const_iterator i = mstl::lower_bound(m_list.begin(), m_list.end(), key);

	if (i != m_list.end() && (*i)->frequency() > 0 && *static_cast<SiteEntry const*>(*i) == key)
		return i - m_list.begin();

	return -1;
}


int
Namebase::findAnnotatorIndex(mstl::string const& name) const
{
	ensureSorted();
	M_REQUIRE(this->type() == Annotator);

	List::const_iterator i = mstl::lower_bound(m_list.begin(), m_list.end(), name);

	if (i != m_list.end() && (*i)->frequency() > 0 && *static_cast<Entry const*>(*i) == name)
		return i - m_list.begin();

	return -1;
}


NamebaseSite const*
Namebase::findSite(mstl::string const& name, country::Code country) const
{
	ensureSorted();
	M_REQUIRE(this->type() == Site);

	NamebaseSite::Key key(name, country);

	List::const_iterator i = mstl::lower_bound(m_list.begin(), m_list.end(), key);

	if (i != m_list.end() && (*i)->frequency() > 0 && *static_cast<SiteEntry const*>(*i) == key)
		return static_cast<NamebaseSite*>(*i);

	return nullptr;
}


int
Namebase::search(mstl::string const& name, unsigned startIndex) const
{
	ensureSorted();
	M_REQUIRE(startIndex == InvalidIndex || startIndex < size());

	unsigned skip = 0;

	if (startIndex != InvalidIndex && *m_list[startIndex] < name)
		skip = startIndex;

	List::const_iterator i = mstl::lower_bound(m_list.begin() + skip, m_list.end(), name);
	return i == m_list.end() ? -1 : i - m_list.begin();
}


void
Namebase::clear()
{
	M_REQUIRE(!isReadonly());

	beforeClear();

	m_list.clear();
	clearHash();
	m_unsorted = false;
//	m_freeSet.clear();
//	m_reuseSet.clear();
	m_lookupSet.clear();
	m_map.clear();

	m_maxFreq = 0;
	m_maxUsage = 0;
	m_used = 0;
	m_nextId = 0;

	m_isConsistent = true;
	m_isPrepared = true;
	m_isModified = true;
//	m_freeSetIsEmpty = true;

	if (m_emptyAnnotator)
		m_emptyAnnotator->setFrequency(0);

	if (m_emptySite)
		m_emptySite->setFrequency(0);

	m_stringAllocator.clear();

	switch (m_type)
	{
		case Player:	m_playerAllocator->clear(); break;
		case Event:		m_eventAllocator->clear(); break;
		case Site:		m_siteAllocator->clear(); break;
		default:			m_entryAllocator->clear(); break;
	}
}


char*
Namebase::alloc(unsigned length)
{
	M_REQUIRE(length <= NamebaseEntry::MaxNameLength);

	char* s = m_stringAllocator.alloc(length + 1);
	s[length] = '\0';
	return s;
}


void
Namebase::shrink(unsigned oldLength, unsigned newLength)
{
	M_REQUIRE(newLength <= NamebaseEntry::MaxNameLength);
	m_stringAllocator.shrink(oldLength + 1, newLength ? newLength + 1 : 0u);
}


void
Namebase::copy(mstl::string& dst, mstl::string const& src)
{
	M_REQUIRE(src.size() <= NamebaseEntry::MaxNameLength);

	unsigned length = src.size();
	char* s = m_stringAllocator.alloc(length + 1);
	::memcpy(s, src, length + 1);
	dst.hook(s, length);
}


void
Namebase::cleanup()
{
	ensureSorted();
	clearHash();
	M_REQUIRE(isReadonly());

	for (List::reverse_iterator i = m_list.rbegin(); i != m_list.rend(); ++i)
	{
		if ((*i)->m_frequency == 0/* && (*i)->m_id >= size_t(i.base() - m_list.begin())*/)
			i = m_list.erase(i.base());
	}

	for (unsigned i = 0, n = m_list.size(); i < n; ++i)
		m_list[i]->m_id = i;
}


void
Namebase::decrRef(Entry* entry)
{
	M_REQUIRE(entry->frequency() > 0);
	M_REQUIRE(type() != Annotator || entry != emptyAnnotator());
//	M_REQUIRE(entry->id() < previousSize());

	m_isConsistent = false;

	if (m_type == Player)
		mstl::safe_cast_ptr<PlayerEntry>(entry)->decrRef();
	else
		entry->decrRef();

//	if (entry->frequency() == 0)
//	{
//		m_freeSet.set(entry->m_id);
//		m_reuseSet.set(entry->m_id);
//		m_freeSetIsEmpty = false;
//	}
}


void
Namebase::update()
{
	ensureSorted();
	clearHash();
	M_REQUIRE(!isReadonly());

//	IdSet	usedSet(mstl::max(List::size_type(m_nextId), m_list.size()));
//	List	prepareSet;

	if (m_isModified)
		m_isOriginal = false;

	unsigned index		= 0;
	unsigned used		= m_used;
	unsigned maxUsage	= m_maxUsage;
	unsigned maxFreq	= m_maxFreq;

	m_maxFreq = 0;
	m_maxUsage = 0;
	m_nextId = 0;
	m_used = 0;

//	m_freeSet.resize(m_list.size());
//	m_freeSet.reset();
//	m_reuseSet.resize(m_list.size());
//	m_freeSetIsEmpty = true;
	m_lookupSet.resize(m_list.size());
	m_lookupSet.reset();
	m_map.resize(m_list.size());

	for (List::iterator i = m_list.begin(); i != m_list.end(); ++i, ++index)
	{
		unsigned freq	= (*i)->m_frequency;
		unsigned id		= (*i)->m_id;

		if (freq)
		{
			if (!(*i)->m_name.empty())
				m_maxUsage = mstl::max(m_maxUsage, freq);

			m_maxFreq = mstl::max(m_maxFreq, freq);
			m_nextId = mstl::max(m_nextId, id + 1);
			m_map[m_used++] = index;
			m_lookupSet.set(index);

//			if (usedSet.test_and_set(id) && m_reuseSet.test(id))
//				prepareSet.push_back(*i);
		}
		else
		{
			m_nextId = mstl::max(m_nextId, id + 1);
//			m_freeSet.set(id);
//			m_freeSetIsEmpty = false;
		}
	}

//	if (!prepareSet.empty())
//	{
//		unsigned id = usedSet.find_first_not();
//
//		for (unsigned i = 0; i < prepareSet.size(); ++i)
//		{
//			M_ASSERT(id != IdSet::npos);
//			prepareSet[i]->m_id = id;
//			usedSet.set(id);
//			m_freeSet.reset(id);
//			m_nextId = mstl::max(m_nextId, id + 1);
//			id = usedSet.find_next_not(id);
//		}
//
//		m_freeSetIsEmpty = m_freeSet.count() == 0;
//	}

//	m_reuseSet.reset();
	m_map.resize(m_used);
	m_isConsistent = true;
	m_isPrepared = true;

	if (used != m_used || maxUsage != m_maxUsage || maxFreq != m_maxFreq)
		m_isModified = true;
}


void
Namebase::setPrepared(unsigned maxFrequency, unsigned maxId, unsigned maxUsage)
{
	ensureSorted();
	clearHash();
	m_used = m_list.size();
	m_isConsistent = true;
	m_isPrepared = true;
	m_isModified = false;
	m_maxFreq = maxFrequency;
	m_maxUsage = maxUsage;
//	m_freeSet.resize(m_used);
//	m_freeSet.reset();
//	m_reuseSet.resize(m_used);
//	m_freeSetIsEmpty = true;
	m_lookupSet.resize(m_list.size());
	m_lookupSet.set();
	m_map.resize(m_used);
	m_nextId = maxId + 1;

	for (unsigned i = 0; i < m_list.size(); ++i)
		m_map[i] = i;
}


unsigned
Namebase::nextFreeId()
{
	M_ASSERT(!m_list.empty());

	return m_nextId++;

//	if (m_freeSetIsEmpty)
//	{
//		M_ASSERT(m_nextId + 1 == m_list.size());
//		return m_nextId++;
//	}
//
//	unsigned id = m_freeSet.find_first();
//
//	if (id == IdSet::npos)
//	{
//		m_freeSetIsEmpty = true;
//		return m_nextId++;
//	}
//	else
//	{
//		m_freeSet.reset(id);
//		m_reuseSet.set(id);
//	}
//
//	return id;
}


int
Namebase::lookupPosition(PlayerEntry const* entry) const
{
	ensureSorted();
	List::const_iterator i = mstl::lower_bound(m_list.begin(), m_list.end(), NamebasePlayer::Key(*entry));
	return i == m_list.end() || *i != entry ? -1 : int(i - m_list.begin());
}


int
Namebase::lookupPosition(EventEntry const* entry) const
{
	ensureSorted();
	List::const_iterator i = mstl::lower_bound(m_list.begin(), m_list.end(), NamebaseEvent::Key(*entry));
	return i == m_list.end() || *i != entry ? -1 : int(i - m_list.begin());
}


int
Namebase::lookupPosition(SiteEntry const* entry) const
{
	ensureSorted();
	List::const_iterator i = mstl::lower_bound(m_list.begin(), m_list.end(), NamebaseSite::Key(*entry));
	return i == m_list.end() || *i != entry ? -1 : int(i - m_list.begin());
}


int
Namebase::lookupPosition(Entry const* entry) const
{
	ensureSorted();
	List::const_iterator i = mstl::lower_bound(m_list.begin(), m_list.end(), entry->name());
	return i == m_list.end() || *i != entry ? -1 : int(i - m_list.begin());
}


void
Namebase::rename(NamebaseEntry* entry, mstl::string const& name)
{
	clearHash();
	M_REQUIRE(!isReadonly());
	M_REQUIRE(entry);
	M_REQUIRE(sys::utf8::validate(name));

	if (name == entry->m_name)
		return;

	if (!m_stringAllocator2)
		m_stringAllocator2 = new StringAllocator(32768);

	char* s = m_stringAllocator2->alloc(name.size() + 1);
	::memcpy(s, name.c_str(), name.size() + 1);
	M_ASSERT(entry->m_name.empty() || entry->m_name.readonly());
	entry->m_name.hook(s);
}


void
Namebase::finishRenaming()
{
	// Preserve every live name before retiring the previous rename arena.
	// Entries not renamed in this batch may still point into that arena.
	if (!m_stringAllocator2) m_stringAllocator2 = new StringAllocator(32768);
	for (unsigned i = 0; i < m_list.size(); ++i)
	{
		mstl::string const& name = m_list[i]->m_name;
		char* copy = m_stringAllocator2->alloc(name.size() + 1);
		::memcpy(copy, name.c_str(), name.size() + 1);
		m_list[i]->m_name.hook(copy);
	}
	mstl::swap(m_stringAllocator2, m_stringAllocator3);
	delete m_stringAllocator2;
	m_stringAllocator2 = nullptr;

	int (*cmpFunc)(void const*, void const*) = nullptr; // prevent compiler warning

	switch (m_type)
	{
		case Player:		cmpFunc = ::compare<NamebasePlayer>; break;
		case Site:			cmpFunc = ::compare<NamebaseSite>; break;
		case Event:			cmpFunc = ::compare<NamebaseEvent>; break;
		case Annotator:	// fallthru
		case Round:			cmpFunc = ::compare<NamebaseEntry>; break;
	}

	m_list.qsort(cmpFunc);
	clearHash();
	m_unsorted = false;
}

// vi:set ts=3 sw=3:
