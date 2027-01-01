// Counts how often characters follow each other, and words are near each other, in many sentences. Writes what
// Sources/Syrinx/Statistics.swift reads.
//
//   g++ -O3 -march=native -o statistics Training/statistics.cc -lpthread
//   statistics <output> <sentences for the characters> <sentences for the words>...
//
// The files have one sentence a line, as Training/sentences.py writes them. It takes about 14 GB of memory.
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <thread>
#include <vector>

using std::vector;
using u8 = uint8_t;
using u16 = uint16_t;
using u32 = uint32_t;
using u64 = uint64_t;
using u128 = unsigned __int128;

// What is kept. More of it takes more room and makes better conversions (see README.md)
constexpr int kOrder = 6;                                         // characters in a row
constexpr int kLeastCount[kOrder + 1] = {0, 1, 1, 3, 4, 5, 6};    // a sequence of n characters is seen this often
constexpr double kLeastGain = 13;                                 // and it changes what the shorter one says by this much
constexpr double kKanaGain = 0.2;                                 // Kana are as they were typed. What follows them seldom matters
constexpr double kLeastSurprise = 30;                             // log likelihood ratio of a pair of words against chance
constexpr int kDistance = 60;                                     // characters between two words that are near

constexpr int kThreads = 4;
constexpr int kTableBits = 25;   // of each thread
constexpr int kSketchBits = 33;  // rough counts, to leave out what is rare before counting

static u64 mix(u64 hash) {
  hash ^= hash >> 32;
  hash *= 0x9E3779B97F4A7C15ull;
  hash ^= hash >> 29;
  hash *= 0xBF58476D1CE4E5B9ull;
  hash ^= hash >> 32;
  return hash;
}

template <class Body>
static void parallel(Body body) {
  vector<std::thread> threads;
  for (int i = 0; i < kThreads; i++) threads.emplace_back(body, i);
  for (auto& thread : threads) thread.join();
}

static void log(const char* text) {
  static const auto start = std::chrono::steady_clock::now();
  fprintf(stderr, "%4.0fs %s\n", std::chrono::duration<double>(std::chrono::steady_clock::now() - start).count(), text);
}

template <class T>
static T* zeros(u64 count) {
  void* memory = mmap(nullptr, count * sizeof(T), PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  if (memory == MAP_FAILED) {
    perror("mmap");
    exit(1);
  }
  madvise(memory, count * sizeof(T), MADV_HUGEPAGE);
  return static_cast<T*>(memory);
}

// MARK: - Reading

struct File {
  const char* data;
  size_t size;

  explicit File(const char* path) {
    int descriptor = open(path, O_RDONLY);
    struct stat status;
    if (descriptor < 0 || fstat(descriptor, &status) < 0) {
      perror(path);
      exit(1);
    }
    size = status.st_size;
    data = static_cast<const char*>(mmap(nullptr, size, PROT_READ, MAP_PRIVATE, descriptor, 0));
  }
};

// Calls `body` with the characters of each line in one of `parts` parts of the files. Leaves out those beyond 16 bits
template <class Body>
static void forEachLine(const vector<File>& files, int part, int parts, Body body) {
  vector<u16> line;
  for (const File& file : files) {
    const char* fileEnd = file.data + file.size;
    const char* next = file.data + file.size / parts * part;
    const char* end = part == parts - 1 ? fileEnd : file.data + file.size / parts * (part + 1);
    if (part > 0) {
      while (next < end && next[-1] != '\n') next++;
    }
    while (next < end) {
      const char* lineEnd = static_cast<const char*>(memchr(next, '\n', fileEnd - next));
      if (!lineEnd) lineEnd = fileEnd;
      line.clear();
      while (next < lineEnd) {
        u8 first = *next;
        int length = first < 0x80 ? 1 : first < 0xE0 ? 2 : first < 0xF0 ? 3 : 4;
        if (next + length > lineEnd) break;
        u32 value = length == 1 ? first : first & (0xFF >> (length + 1));
        for (int i = 1; i < length; i++) value = value << 6 | (next[i] & 0x3F);
        if (length < 4) line.push_back(value);
        next += length;
      }
      next = lineEnd + 1;
      body(line);
    }
  }
}

// MARK: - A map from hashes to small numbers

// A binary fuse filter (Graf and Lemire, 2022) that also holds a value for each key. A slot has `markBits` of the key's hash
// and the value, and takes 1.13 slots a key. A key that is not in it seems to be once in 2^markBits times
static void writeFuseMap(FILE* output, const vector<std::pair<u64, u32>>& entries, int markBits, int valueBits) {
  u64 count = entries.size();
  int slotBits = markBits + valueBits;
  u32 segment = 1u << std::min(18, (int)floor(::log((double)count) / ::log(3.33) + 2.25));
  double factor = std::max(1.125, 0.875 + 0.25 * ::log(1e6) / ::log((double)count));
  u64 segments = (u64(count * factor) + segment - 1) / segment;
  segments = segments > 2 ? segments - 2 : 1;
  u64 slots = (segments + 2) * segment;
  auto place = [&](u64 hash, u64* places) {
    places[0] = u128(hash) * (segments * segment) >> 64;
    places[1] = (places[0] + segment) ^ (hash >> 18 & (segment - 1));
    places[2] = (places[0] + 2ull * segment) ^ (hash & (segment - 1));
  };

  // Take away the keys that are alone in a slot, one after another
  struct Taken {
    u32 entry;
    u8 place;
  };
  vector<Taken> taken;
  u64 seed = 1;
  for (;; seed++) {
    if (seed > 20) {
      fprintf(stderr, "two keys have the same hash\n");
      exit(1);
    }
    vector<u8> counts(slots);
    vector<u32> sums(slots), alone;
    taken.clear();
    u64 places[3];
    for (u64 i = 0; i < count; i++) {
      place(mix(entries[i].first + seed), places);
      for (u64 slot : places) {
        if (counts[slot] < 250) counts[slot]++;
        sums[slot] ^= i;
      }
    }
    for (u64 slot = 0; slot < slots; slot++) {
      if (counts[slot] == 1) alone.push_back(slot);
    }
    while (!alone.empty()) {
      u32 slot = alone.back();
      alone.pop_back();
      if (counts[slot] != 1) continue;
      u32 entry = sums[slot];
      place(mix(entries[entry].first + seed), places);
      for (int i = 0; i < 3; i++) {
        if (places[i] == slot) taken.push_back({entry, u8(i)});
        counts[places[i]]--;
        sums[places[i]] ^= entry;
        if (counts[places[i]] == 1) alone.push_back(places[i]);
      }
    }
    if (taken.size() == count) break;
  }

  // Then fill those slots in the opposite order
  vector<u32> values(slots);
  for (u64 i = count; i--;) {
    u64 places[3], hash = mix(entries[taken[i].entry].first + seed);
    place(hash, places);
    u32 value = (u32(hash >> 20) & ((1u << markBits) - 1)) << valueBits | entries[taken[i].entry].second;
    for (int j = 0; j < 3; j++) {
      if (j != taken[i].place) value ^= values[places[j]];
    }
    values[places[taken[i].place]] = value;
  }
  vector<u8> bytes(((slots * slotBits + 7) / 8 + 8 + 7) / 8 * 8);
  for (u64 i = 0; i < slots; i++) {
    u64 bit = i * slotBits, word;
    memcpy(&word, &bytes[bit / 8], 8);
    word |= u64(values[i]) << (bit % 8);
    memcpy(&bytes[bit / 8], &word, 8);
  }
  u64 header[6] = {seed, segment, segments, u64(markBits), u64(valueBits), bytes.size()};
  fwrite(header, 8, 6, output);
  fwrite(bytes.data(), 1, bytes.size(), output);
  fprintf(stderr, "      %lu keys, %zu bytes\n", count, bytes.size());
}

// MARK: - Characters

// A sequence of characters, the last in the lowest bits, with its length above them
using Sequence = u128;
constexpr u16 kStart = 1, kEnd = 2;  // of a sentence

static Sequence sequence(u128 characters, int length) { return u128(length) << (16 * length) | characters; }
static u128 characters(Sequence sequence, int length) { return sequence & ((u128(1) << (16 * length)) - 1); }
static Sequence withoutLast(Sequence s, int length) { return sequence(characters(s, length) >> 16, length - 1); }
static Sequence withoutFirst(Sequence s, int length) { return sequence(characters(s, length - 1), length - 1); }
static u64 hash(Sequence s) { return mix(u64(s) * 0x9E3779B97F4A7C15ull ^ mix(u64(s >> 64) + 0x1234567)); }
static int lengthOf(Sequence s) {
  int length = 0;
  while (s >> 16) {
    s >>= 16;
    length++;
  }
  return length;
}
static bool isKana(Sequence s, int length) {
  for (int i = 0; i < length; i++, s >>= 16) {
    u32 character = u16(s);
    if ((character >= 0x30A1 && character <= 0x30FA) || character >= 0x4E00 || character == 0x3005) return false;
  }
  return true;
}

// Kneser-Ney smoothing: what is counted is how many different characters come before a sequence. Each thread has the
// sequences with some first characters
struct __attribute__((packed)) Entry {
  Sequence key;
  u32 count;    // how often it is seen
  u32 befores;  // how many characters come before it. Or how often it is seen, for the longest and at the start of a sentence
};
struct Table {
  vector<Entry> entries;
  vector<float> total;  // of the counts of what follows
  vector<float> kept;   // of those, what goes to the sequences that are kept
  vector<float> gain;
  vector<u8> length, isKept;
  u64 used = 0;
  static constexpr u64 mask = (1ull << kTableBits) - 1;

  u64 find(Sequence key, u64 hash) const {
    u64 i = hash >> 3 & mask;
    while (entries[i].count && entries[i].key != key) i = (i + 1) & mask;
    return i;
  }
};
static Table tables[kThreads];
static double allCharacters;

static int owner(u16 first) { return mix(first * 77777ull + 5) % kThreads; }

struct Place {
  Table* table;
  u64 index;
  bool exists() const { return table->entries[index].count; }
  double befores() const { return table->entries[index].befores; }
};
static Place find(Sequence key, int length) {
  Table& table = tables[owner(u16(key >> (16 * (length - 1))))];
  return {&table, table.find(key, hash(key))};
}

static double discount(double count) { return count < 1.5 ? 0.6 * count : count < 2.5 ? 1.05 : 1.4; }
static double leftover(const Place& place) {
  double total = place.table->total[place.index];
  return std::max(1e-4, (total - place.table->kept[place.index]) / total);
}

// How likely the last character is after the others, knowing only the sequences that are kept
static double probability(Sequence key, int length) {
  Place place = find(key, length);
  if (length == 1) return ((place.exists() ? place.befores() : 0) + 0.01) / (allCharacters + 100);
  Place before = find(withoutLast(key, length), length - 1);
  double shorter = probability(withoutFirst(key, length), length - 1);
  if (!before.exists()) return shorter;
  double total = before.table->total[before.index];
  if (total <= 0) return shorter;
  bool isKept = place.exists() && place.table->isKept[place.index];
  return (isKept ? (place.befores() - discount(place.befores())) / total : 0) + leftover(before) * shorter;
}

static void addTo(float* sum, float value) {
  u32 old, next;
  float number;
  do {
    memcpy(&old, sum, 4);
    memcpy(&number, &old, 4);
    number += value;
    memcpy(&next, &number, 4);
  } while (!__atomic_compare_exchange_n(reinterpret_cast<u32*>(sum), &old, next, false, __ATOMIC_RELAXED, __ATOMIC_RELAXED));
}

template <class Body>
static void forEachEntry(Body body) {
  parallel([&](int thread) {
    Table& table = tables[thread];
    for (u64 i = 0; i <= Table::mask; i++) {
      if (table.entries[i].count) body(thread, table, i);
    }
  });
}

static void countSequences(const vector<File>& files) {
  auto withEnds = [](const vector<u16>& line, vector<u16>& result) {
    result.assign(1, kStart);
    result.insert(result.end(), line.begin(), line.end());
    result.push_back(kEnd);
  };

  u8* sketch = zeros<u8>(1ull << kSketchBits);
  parallel([&](int thread) {
    u64 waiting[64] = {};
    int next = 0;
    vector<u16> text;
    auto count = [&](u64 place) {
      if (sketch[place] < 127) sketch[place]++;
    };
    forEachLine(files, thread, kThreads, [&](const vector<u16>& line) {
      withEnds(line, text);
      for (size_t i = 0; i < text.size(); i++) {
        u128 characters = text[i];
        for (int n = 2; n <= kOrder && i + n <= text.size(); n++) {
          characters = characters << 16 | text[i + n - 1];
          u64 place = hash(sequence(characters, n)) >> (64 - kSketchBits);
          count(waiting[next]);
          waiting[next] = place;
          __builtin_prefetch(sketch + place, 1);
          next = (next + 1) & 63;
        }
      }
    });
    for (u64 place : waiting) count(place);
  });
  log("counted roughly");

  // The top bit in the sketch: seen with this character before it
  parallel([&](int thread) {
    Table& table = tables[thread];
    table.entries.assign(Table::mask + 1, Entry{});
    struct Waiting {
      Sequence key;
      u64 hash;
      bool isNew;
    };
    Waiting waiting[64] = {};
    int next = 0;
    auto count = [&](const Waiting& item) {
      if (!item.key) return;
      Entry& entry = table.entries[table.find(item.key, item.hash)];
      if (!entry.count) {
        if (++table.used > Table::mask * 9 / 10) {
          fprintf(stderr, "too many sequences\n");
          exit(1);
        }
        entry.key = item.key;
      }
      entry.count++;
      entry.befores += item.isNew;
    };
    vector<u16> text;
    forEachLine(files, 0, 1, [&](const vector<u16>& line) {
      withEnds(line, text);
      for (bool isReady : {false, true}) {
        for (size_t i = 0; i < text.size(); i++) {
          if (owner(text[i]) != thread) continue;
          u128 characters = 0;
          for (int n = 1; n <= kOrder && i + n <= text.size(); n++) {
            characters = characters << 16 | text[i + n - 1];
            Sequence key = sequence(characters, n);
            u64 keyHash = hash(key);
            bool hasBefore = n < kOrder && i > 0;
            u64 withBefore = hasBefore ? hash(sequence(u128(text[i - 1]) << (16 * n) | characters, n + 1)) >> (64 - kSketchBits) : 0;
            if (!isReady) {
              __builtin_prefetch(sketch + (keyHash >> (64 - kSketchBits)));
              if (hasBefore) __builtin_prefetch(sketch + withBefore, 1);
              continue;
            }
            if (n > 1 && (sketch[keyHash >> (64 - kSketchBits)] & 127) < kLeastCount[n]) break;
            bool isNew = !hasBefore;
            if (hasBefore && !(sketch[withBefore] & 128)) {
              sketch[withBefore] |= 128;
              isNew = true;
            }
            count(waiting[next]);
            waiting[next] = {key, keyHash, isNew};
            __builtin_prefetch(&table.entries[keyHash >> 3 & Table::mask], 1);
            next = (next + 1) & 63;
          }
        }
      }
    });
    for (const Waiting& item : waiting) count(item);
  });
  munmap(sketch, 1ull << kSketchBits);
  log("counted");
}

// `kept` of every sequence
static void sumKept() {
  parallel([&](int thread) { std::fill(tables[thread].kept.begin(), tables[thread].kept.end(), 0.f); });
  forEachEntry([](int, Table& table, u64 i) {
    if (!table.isKept[i] || table.length[i] < 2) return;
    Place before = find(withoutLast(table.entries[i].key, table.length[i]), table.length[i] - 1);
    if (before.exists()) addTo(&before.table->kept[before.index], table.entries[i].befores - discount(table.entries[i].befores));
  });
}

static void writeSequences(FILE* output, const vector<File>& files) {
  countSequences(files);
  for (Table& table : tables) {
    for (auto* values : {&table.total, &table.kept, &table.gain}) values->assign(Table::mask + 1, 0);
    table.length.assign(Table::mask + 1, 0);
    table.isKept.assign(Table::mask + 1, 0);
    for (u64 i = 0; i <= Table::mask; i++) {
      const Entry& entry = table.entries[i];
      if (!entry.count) continue;
      int length = table.length[i] = lengthOf(entry.key);
      table.isKept[i] = length == 1 || entry.count >= u32(kLeastCount[length]);
      if (length == 1) allCharacters += entry.befores;
      // What is too rare to be in the table counts too, or a rare one would look certain after others as rare
      table.total[i] = 0.9f * entry.count;
    }
  }
  forEachEntry([](int, Table& table, u64 i) {
    if (table.length[i] < 2) return;
    Place before = find(withoutLast(table.entries[i].key, table.length[i]), table.length[i] - 1);
    if (before.exists()) addTo(&before.table->total[before.index], table.entries[i].befores - 0.9f * table.entries[i].count);
  });

  // Leave out the sequences that say much the same as shorter ones
  sumKept();
  forEachEntry([](int, Table& table, u64 i) {
    int length = table.length[i];
    if (!table.isKept[i] || length < 2) return;
    Sequence key = table.entries[i].key;
    Place before = find(withoutLast(key, length), length - 1);
    double without = (before.exists() ? leftover(before) : 1) * probability(withoutFirst(key, length), length - 1);
    table.gain[i] = (isKana(key, length) ? kKanaGain : 1) * table.entries[i].count * fabs(::log(probability(key, length) / std::max(without, 1e-12)));
  });
  forEachEntry([](int, Table& table, u64 i) {
    table.isKept[i] = table.length[i] == 1 || (table.isKept[i] && table.gain[i] >= kLeastGain);
  });
  sumKept();
  log("chose the sequences");

  // 8 bits for each: log10 of how likely the last character is, and of what is left for those not seen after the sequence.
  // The first codes are for the sequences that nothing longer begins with
  constexpr int kAlone = 64, kLikelihoods = 24, kLeftovers = 8, kBits = 8, kMarkBits = 12;
  constexpr double kLeastLikelihood = -6.5, kLeastLeftover = -2;
  auto code = [](double value, double least, int count) { return std::clamp(int((1 - value / least) * count), 0, count - 1); };
  vector<vector<std::pair<u64, u32>>> parts(kThreads);
  forEachEntry([&](int thread, Table& table, u64 i) {
    if (!table.isKept[i] && table.kept[i] <= 0) return;
    Sequence key = table.entries[i].key;
    u64 keyHash = 0;
    for (int j = 0; j < table.length[i]; j++) keyHash = mix(keyHash * 31 + u16(key >> (16 * j)) + 1);
    double likelihood = log10(probability(key, table.length[i]));
    u32 value = table.kept[i] > 0 ? kAlone + code(likelihood, kLeastLikelihood, kLikelihoods) * kLeftovers +
                                        code(log10(leftover({&table, i})), kLeastLeftover, kLeftovers)
                                  : code(likelihood, kLeastLikelihood, kAlone);
    parts[thread].push_back({keyHash, value});
  });
  for (Table& table : tables) table = Table{};
  vector<std::pair<u64, u32>> entries;
  for (auto& part : parts) {
    entries.insert(entries.end(), part.begin(), part.end());
    vector<std::pair<u64, u32>>().swap(part);
  }
  writeFuseMap(output, entries, kMarkBits, kBits);
  float likelihoods[1 << kBits] = {}, leftovers[1 << kBits] = {};
  for (int i = 0; i < kAlone; i++) likelihoods[i] = kLeastLikelihood * (1 - (i + 0.5) / kAlone);
  for (int i = 0; i < kLikelihoods * kLeftovers; i++) {
    likelihoods[kAlone + i] = kLeastLikelihood * (1 - (i / kLeftovers + 0.5) / kLikelihoods);
    leftovers[kAlone + i] = kLeastLeftover * (1 - (i % kLeftovers + 0.5) / kLeftovers);
  }
  fwrite(likelihoods, 4, 1 << kBits, output);
  fwrite(leftovers, 4, 1 << kBits, output);
  log("wrote the sequences");
}

// MARK: - Words

// A word that says what a sentence is about, as in Statistics.swift: two kanji in a row, a kanji alone, or a word in katakana
struct Topic {
  u64 hash;
  int end;
};

static void findTopics(const vector<u16>& text, vector<Topic>& topics) {
  enum Kind { other, katakana, kanji };
  auto kind = [&](size_t i) {
    u16 character = text[i];
    return character >= 0x30A1 && character <= 0x30FF ? katakana : (character >= 0x4E00 && character <= 0x9FFF) || character == 0x3005 ? kanji : other;
  };
  auto add = [&](size_t start, size_t end) {
    u64 hash = 1469598103934665603ull;
    for (size_t i = start; i < end; i++) hash = (hash ^ text[i]) * 1099511628211ull;
    topics.push_back({mix(hash), int(end)});
  };
  topics.clear();
  for (size_t start = 0, end; start < text.size(); start = end) {
    end = start + 1;
    while (end < text.size() && kind(end) == kind(start)) end++;
    if (kind(start) == katakana && end - start > 1) add(start, end);
    if (kind(start) != kanji) continue;
    if (end - start == 1) {
      // 0本 is not a book
      add(start > 0 && text[start - 1] == '0' ? start - 1 : start, end);
    } else {
      for (size_t i = start; i + 2 <= end; i++) add(i, i + 2);
    }
  }
}

// Calls `body` with each pair of words that are near each other, in one sentence or with one of them in the sentence before,
// and with each word
template <class Each, class Pair>
static void forEachPair(const vector<File>& files, int part, int parts, Each each, Pair pair) {
  vector<u16> before, text;
  vector<Topic> topics;
  forEachLine(files, part, parts, [&](const vector<u16>& line) {
    if (line.empty()) return;
    text.assign(before.end() - std::min<size_t>(before.size(), kDistance), before.end());
    text.push_back('\n');
    int start = text.size();
    text.insert(text.end(), line.begin(), line.end());
    before = line;
    findTopics(text, topics);
    for (size_t i = 0; i < topics.size(); i++) {
      if (topics[i].end <= start) continue;
      each(topics[i].hash);
      for (size_t j = 0; j < i; j++) {
        if (topics[i].end - topics[j].end <= kDistance && topics[i].hash != topics[j].hash) pair(topics[i].hash, topics[j].hash);
      }
    }
  });
}

static void writePairs(FILE* output, const vector<File>& files) {
  constexpr int kPairBits = 31, kWordBits = 26;
  auto key = [](u64 one, u64 other) { return mix(std::min(one, other) * 31 + std::max(one, other)); };
  u16* rough = zeros<u16>(1ull << kPairBits);
  vector<u32> words(1 << kWordBits);
  u64 wordCount = 0, pairCount = 0;
  parallel([&](int thread) {
    u64 ownWords = 0, ownPairs = 0, waiting[64] = {};
    int next = 0;
    auto each = [&](u64 word) {
      __atomic_fetch_add(&words[word >> (64 - kWordBits)], 1, __ATOMIC_RELAXED);
      ownWords++;
    };
    forEachPair(files, thread, kThreads, each, [&](u64 one, u64 other) {
      ownPairs++;
      if (rough[waiting[next]] < 65535) rough[waiting[next]]++;
      waiting[next] = key(one, other) >> (64 - kPairBits);
      __builtin_prefetch(rough + waiting[next], 1);
      next = (next + 1) & 63;
    });
    __atomic_fetch_add(&wordCount, ownWords, __ATOMIC_RELAXED);
    __atomic_fetch_add(&pairCount, ownPairs, __ATOMIC_RELAXED);
  });
  log("counted the words roughly");

  // Count again, exactly, those that may be seen more or less often than by chance
  const double chance = 2.0 * pairCount / wordCount / wordCount;
  auto surprise = [](double seen, double expected) { return seen * ::log(seen / expected) - (seen - expected); };
  struct Pair {
    u64 key;
    float expected;
    u32 count;
  };
  vector<vector<Pair>> parts(kThreads);
  parallel([&](int thread) {
    vector<Pair>& pairs = parts[thread];
    pairs.assign(1 << 23, Pair{});
    u64 used = 0;
    auto find = [](const vector<Pair>& pairs, u64 key) {
      u64 mask = pairs.size() - 1, i = key >> 4 & mask;
      while (pairs[i].key && pairs[i].key != key) i = (i + 1) & mask;
      return i;
    };
    forEachPair(files, 0, 1, [](u64) {}, [&](u64 one, u64 other) {
      u64 pairKey = key(one, other);
      if (int(pairKey % kThreads) != thread) return;
      double seen = rough[pairKey >> (64 - kPairBits)];
      if (seen < 2) return;
      double expected = chance * words[one >> (64 - kWordBits)] * words[other >> (64 - kWordBits)];
      // The rough count may be too high
      if (surprise(seen > expected ? seen : 0.3 * seen, expected) < kLeastSurprise) return;
      u64 i = find(pairs, pairKey);
      if (!pairs[i].key) {
        if (++used > pairs.size() * 2 / 3) {
          vector<Pair> larger(pairs.size() * 2);
          for (const Pair& pair : pairs) {
            if (pair.key) larger[find(larger, pair.key)] = pair;
          }
          pairs.swap(larger);
          i = find(pairs, pairKey);
        }
        pairs[i] = {pairKey, float(expected), 0};
      }
      pairs[i].count++;
    });
  });
  munmap(rough, 2ull << kPairBits);
  log("counted the words");

  // 4 bits for each: how much more often than by chance, as a logarithm
  constexpr int kBits = 4, kMarkBits = 10;
  constexpr double kLeast = -3, kMost = 7;
  vector<std::pair<u64, u32>> entries;
  for (const auto& pairs : parts) {
    for (const Pair& pair : pairs) {
      if (!pair.key || surprise(pair.count, pair.expected) < kLeastSurprise) continue;
      double affinity = ::log((pair.count + 1) / (pair.expected + 1));
      if (fabs(affinity) < 0.3) continue;
      entries.push_back({pair.key, u32(std::clamp(int((affinity - kLeast) / (kMost - kLeast) * (1 << kBits)), 0, (1 << kBits) - 1))});
    }
  }
  vector<vector<Pair>>().swap(parts);
  writeFuseMap(output, entries, kMarkBits, kBits);
  float affinities[1 << kBits];
  for (int i = 0; i < 1 << kBits; i++) affinities[i] = kLeast + (kMost - kLeast) * (i + 0.5) / (1 << kBits);
  fwrite(affinities, 4, 1 << kBits, output);
  log("wrote the words");
}

int main(int count, char** arguments) {
  if (count < 4) {
    fprintf(stderr, "usage: statistics <output> <sentences for the characters> <sentences for the words>...\n");
    return 64;
  }
  FILE* output = fopen(arguments[1], "wb");
  if (!output) {
    perror(arguments[1]);
    return 1;
  }
  const u32 header[2] = {0x53544154, 1};
  fwrite(header, 4, 2, output);
  log("start");
  writeSequences(output, {File(arguments[2])});
  vector<File> files;
  for (int i = 3; i < count; i++) files.emplace_back(arguments[i]);
  writePairs(output, files);
  return fclose(output) == 0 ? 0 : 1;
}
