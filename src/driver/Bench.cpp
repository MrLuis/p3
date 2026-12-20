// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Bench.cpp - p3 bench, the benchmark runner -------------------------===//
//
// See Bench.h. The runner's output is the lines `p3bench: ...` of the
// benchmarking unit. Times are kept in picoseconds, as integers, so that this
// compiler and the self-hosted one round them the same way.
//
//===----------------------------------------------------------------------===//

#include "p3/Driver/Bench.h"
#include "Runner.h"

#include "p3/Basic/Diagnostics.h"
#include "p3/Basic/SourceManager.h"
#include "p3/Driver/Project.h"

#include "llvm/ADT/StringExtras.h"
#include "llvm/Support/JSON.h"
#include "llvm/Support/MemoryBuffer.h"
#include "llvm/Support/raw_ostream.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <map>

using namespace p3;
using namespace p3::runner;

namespace {

struct Bench {
  Marked M;
  int64_t Ps = 0, Spread = 0; ///< time per call; spread in 1/1000 percent
  std::string Ns, Mad, Iters, Samples; ///< as the runner wrote them
  std::string Allocs, Bytes;           ///< per call, the same
  int64_t BeforeAllocs = -1;           ///< --compare: the baseline's, 1/1000
  int64_t Before = 0;                  ///< --compare: the baseline's time (0: none)
  int64_t Change = 0;                  ///< from Before, in 1/10 percent
  const char *Verdict = nullptr;       ///< "slower", "faster" or "same"
};

/// What --compare knows of a benchmark.
struct Baseline {
  int64_t Ps = 0, Spread = 0;
  std::vector<int64_t> Samples;
  int64_t Allocs = -1; ///< 1/1000 per call (-1: not saved)
};

struct Options {
  bool List = false, Json = false;
  std::string Filter, Time, Count, Save, Compare, FailAbove;
  std::string ProfileBuild; ///< p3 profile --bench: where the path goes
  unsigned OptLevel = 2;
  std::vector<std::string> IncludeDirs, Inputs;
};

void usage(llvm::raw_ostream &OS) {
  OS << "usage: p3 bench [--list] [--filter=TEXT] [--json] [--time=SECONDS] "
        "[--count=N]\n"
        "                [--save=FILE] [--compare=FILE] [--fail-above=PERCENT]\n"
        "                [-O level] [-I dir]... <file|directory>...\n"
        "  Times the benchmarks (procedures marked [Bench], without parameters,\n"
        "  in the interface of a unit) of the units in the files; a directory:\n"
        "  its .pas, .pp, .p, .lpr and .dpr files.\n"
        "  --list          list the benchmarks, run none\n"
        "  --filter=TEXT   run those whose name (Unit.Procedure) has TEXT\n"
        "  --json          write the result as JSON\n"
        "  --time=SECONDS  measuring time per benchmark (1)\n"
        "  --count=N       samples per benchmark (10)\n"
        "  --save=FILE     also write the result, as --json does, to FILE\n"
        "  --compare=FILE  compare with a result saved before\n"
        "  --fail-above=P  with --compare: exit 1 if one is more than P percent\n"
        "                  slower, beyond the noise\n"
        "  -O level        optimization of the build (2)\n"
        "  -I dir          where to look for units, besides the project's\n";
}

/// "123.456" as 123456 (three decimals).
int64_t thousandths(llvm::StringRef S) {
  auto [Whole, Frac] = S.split('.');
  int64_t W = 0;
  Whole.getAsInteger(10, W);
  int64_t F = 0;
  for (unsigned I = 0; I < 3; ++I)
    F = F * 10 + (I < Frac.size() ? Frac[I] - '0' : 0);
  return W * 1000 + F;
}

/// V with Decimals digits after the point; V is in units of 10^-Decimals.
std::string fixed(int64_t V, unsigned Decimals) {
  std::string S = std::to_string(V);
  if (!Decimals)
    return S;
  while (S.size() <= Decimals)
    S.insert(0, "0");
  S.insert(S.size() - Decimals, ".");
  return S;
}

/// A time per call with three digits, in the unit that suits it.
std::string shownTime(int64_t Ps) {
  int64_t Scale = 1000;
  const char *Unit = " ns";
  if (Ps >= 999500000000) {
    Scale = 1000000000000;
    Unit = " s";
  } else if (Ps >= 999500000) {
    Scale = 1000000000;
    Unit = " ms";
  } else if (Ps >= 999500) {
    Scale = 1000000;
    Unit = " us";
  }
  unsigned Decimals = Ps * 1000 < 9995 * Scale ? 2
                      : Ps * 100 < 9995 * Scale ? 1
                                                : 0;
  int64_t Pow = Decimals == 2 ? 100 : Decimals == 1 ? 10 : 1;
  return fixed((Ps * Pow + Scale / 2) / Scale, Decimals) + Unit;
}

std::string padRight(llvm::StringRef S, size_t W) {
  return S.str() + std::string(S.size() < W ? W - S.size() : 0, ' ');
}

std::string padLeft(llvm::StringRef S, size_t W) {
  return std::string(S.size() < W ? W - S.size() : 0, ' ') + S.str();
}

/// Allocations per call (in 1/1000): a whole number, or two decimals.
std::string shownCount(int64_t Milli) {
  if (Milli % 1000 == 0)
    return std::to_string(Milli / 1000);
  return fixed((Milli + 5) / 10, 2);
}

std::string fullName(const Bench &B) {
  return B.M.Unit + "." + B.M.Name + (B.M.Arg.empty() ? "" : "/" + B.M.Arg);
}

/// The samples of a benchmark, as picoseconds.
std::vector<int64_t> samplesOf(llvm::StringRef List) {
  std::vector<int64_t> Out;
  while (!List.empty()) {
    auto [First, Others] = List.split(',');
    Out.push_back(thousandths(First));
    List = Others;
  }
  return Out;
}

/// Of a sorted list that is not empty.
int64_t median(const std::vector<int64_t> &V) {
  return (V[(V.size() - 1) / 2] + V[V.size() / 2] + 1) / 2;
}

/// The time and spread of a benchmark from the samples of all its launches.
void summarize(Bench &B) {
  std::vector<int64_t> Sorted = samplesOf(B.Samples);
  std::sort(Sorted.begin(), Sorted.end());
  B.Ps = median(Sorted);
  for (int64_t &V : Sorted)
    V = V > B.Ps ? V - B.Ps : B.Ps - V;
  std::sort(Sorted.begin(), Sorted.end());
  B.Spread = B.Ps > 0 ? (median(Sorted) * 100000 + B.Ps / 2) / B.Ps : 0;
  B.Ns = fixed(B.Ps, 3);
  B.Mad = fixed(B.Spread, 3);
}

/// Reads the runner's lines into the benchmarks of one unit.
void readResults(llvm::StringRef Text, std::vector<Bench> &Benches) {
  while (!Text.empty()) {
    auto [Line, Rest] = Text.split('\n');
    Text = Rest;
    Line = Line.rtrim('\r');
    if (!Line.consume_front("p3bench: "))
      continue;
    if (Line.consume_front("ok ")) {
      llvm::SmallVector<llvm::StringRef, 7> F;
      Line.split(F, ' ');
      if (F.size() != 7 || !F[1].consume_front("ns=") ||
          !F[2].consume_front("mad=") || !F[3].consume_front("iters=") ||
          !F[4].consume_front("allocs=") || !F[5].consume_front("bytes=") ||
          !F[6].consume_front("samples="))
        continue;
      for (Bench &B : Benches)
        if (fullName(B) == F[0]) {
          if (B.M.Status != "fail") // (a launch before failed)
            B.M.Status = "ok";
          B.Iters = F[3].str();
          B.Allocs = F[4].str();
          B.Bytes = F[5].str();
          B.Samples += (B.Samples.empty() ? "" : ",") + F[6].str();
        }
    } else if (Line.consume_front("fail ")) {
      auto [Name, Message] = Line.split(": ");
      for (Bench &B : Benches)
        if (fullName(B) == Name) {
          B.M.Status = "fail";
          B.M.Message = Message.str();
        }
    }
  }
}

/// Reads a file written by --save (or --json).
bool readBaseline(const std::string &File, std::map<std::string, Baseline> &Out) {
  auto Buf = llvm::MemoryBuffer::getFile(File);
  if (!Buf) {
    llvm::errs() << "p3: error: cannot read '" << File << "'\n";
    return false;
  }
  auto Root = llvm::json::parse((*Buf)->getBuffer());
  const llvm::json::Object *Obj = nullptr;
  if (Root)
    Obj = Root->getAsObject();
  else
    llvm::consumeError(Root.takeError());
  const llvm::json::Array *Arr = nullptr;
  if (Obj && Obj->getInteger("p3Bench") == 1)
    Arr = Obj->getArray("benchmarks");
  if (!Arr) {
    llvm::errs() << "p3: error: '" << File
                 << "' is not a result of 'p3 bench'\n";
    return false;
  }
  for (const llvm::json::Value &V : *Arr) {
    const llvm::json::Object *B = V.getAsObject();
    if (!B)
      continue;
    auto Name = B->getString("name");
    auto Ns = B->getNumber("ns");
    auto Spread = B->getNumber("spread");
    if (Name && Ns && Spread && *Ns > 0 && *Ns < 1e13 && *Spread >= 0 &&
        *Spread < 1e9) {
      Baseline &Old = Out[Name->str()];
      Old = {std::llround(*Ns * 1000), std::llround(*Spread * 1000), {}, -1};
      if (auto A = B->getNumber("allocs"); A && *A >= 0 && *A < 1e13)
        Old.Allocs = std::llround(*A * 1000);
      if (const llvm::json::Array *Samples = B->getArray("samples"))
        for (const llvm::json::Value &S : *Samples)
          if (auto T = S.getAsNumber(); T && *T >= 0 && *T < 1e13 &&
                                        Old.Samples.size() < 1000)
            Old.Samples.push_back(std::llround(*T * 1000));
    }
  }
  return true;
}

/// The Mann-Whitney U test: whether the two sets of samples differ more than
/// chance would have them, at the 5 percent level (two-sided; the normal
/// approximation, corrected for ties and continuity).
bool significant(const std::vector<int64_t> &A, const std::vector<int64_t> &B) {
  // U is how many pairs have A's sample above B's; a tie counts half.
  int64_t Twice = 0;
  for (int64_t X : A)
    for (int64_t Y : B)
      Twice += X > Y ? 2 : X == Y ? 1 : 0;
  std::vector<int64_t> All(A);
  All.insert(All.end(), B.begin(), B.end());
  std::sort(All.begin(), All.end());
  double Ties = 0;
  for (size_t I = 0, J = 0; I < All.size(); I = J) {
    while (J < All.size() && All[J] == All[I])
      ++J;
    double T = static_cast<double>(J - I);
    Ties += T * T * T - T;
  }
  double N = static_cast<double>(A.size()), M = static_cast<double>(B.size());
  double Total = N + M;
  double Variance =
      N * M / 12 * (Total + 1 - Ties / (Total * (Total - 1)));
  double Distance = static_cast<double>(Twice) / 2 - N * M / 2;
  if (Distance < 0)
    Distance = -Distance;
  Distance -= 0.5;
  return Distance > 0 && Distance * Distance > 3.841458820694124 * Variance;
}

/// Compares B with its baseline. With four samples or more on both sides, the
/// difference is real if the test says so and it is at least 2 percent; with
/// fewer (too few for the test ever to say so), if it is beyond three times
/// the larger spread, and 2 percent.
void compare(Bench &B, const std::map<std::string, Baseline> &Old) {
  auto It = Old.find(fullName(B));
  if (It == Old.end() || It->second.Ps <= 0 || B.M.Status != "ok")
    return;
  B.Before = It->second.Ps;
  B.BeforeAllocs = It->second.Allocs;
  int64_t Diff = B.Ps - B.Before;
  int64_t Abs = Diff < 0 ? -Diff : Diff;
  std::vector<int64_t> Now = samplesOf(B.Samples);
  bool Tested = Now.size() >= 4 && It->second.Samples.size() >= 4;
  int64_t Noise = 20; // (in 1/10 percent)
  if (!Tested)
    Noise = std::max<int64_t>(
        (3 * std::max(B.Spread, It->second.Spread) + 50) / 100, 20);
  B.Change = (Abs * 1000 + B.Before / 2) / B.Before;
  if (Diff < 0)
    B.Change = -B.Change;
  bool Same = Abs * 1000 <= Noise * B.Before ||
              (Tested && !significant(Now, It->second.Samples));
  B.Verdict = Same ? "same"
              : Diff > 0                     ? "slower"
                                             : "faster";
}

std::string signedPercent(int64_t Tenths) {
  return (Tenths < 0 ? "-" : "+") + fixed(Tenths < 0 ? -Tenths : Tenths, 1);
}

/// Builds and runs the runner for the benchmarks of one unit.
bool runUnit(const Options &O, std::vector<Bench> &Benches) {
  const std::string &Unit = Benches.front().M.Unit;
  std::string Source = "program p3bench_runner;\n{$H+}\nuses benchmarking, " +
                       Unit + ";\nbegin\n";
  std::string Wrappers, Calls;
  unsigned N = 0;
  for (const Bench &B : Benches) {
    std::string Proc = B.M.Name;
    if (!B.M.Arg.empty()) { // a procedure that passes the size
      Proc = "p3bench_" + std::to_string(++N);
      Wrappers += "procedure " + Proc + ";\nbegin\n  " + B.M.Name +
                  "(Opaque(Int64(" + B.M.Arg + ")));\nend;\n";
    }
    Calls += "  RunBench('" + fullName(B) + "', @" + Proc + ");\n";
  }
  size_t Begin = Source.rfind("begin\n");
  Source.insert(Begin, Wrappers);
  Source += Calls + "  halt(Finish);\nend.\n";

  CompilerOptions Opts = baseOptions(O.IncludeDirs);
  Opts.OptLevel = O.OptLevel;
  Opts.GivenOptLevel = true;
  // The samples are spread over several launches of the program: those of
  // one launch agree better with each other than two launches do, and a
  // comparison has to see how much launches differ.
  int Count = 10;
  if (!O.Count.empty())
    llvm::StringRef(O.Count).getAsInteger(10, Count);
  int64_t Micros = thousandths(O.Time.empty() ? "1" : O.Time) * 1000;
  int Number = std::min(Count, 10);
  std::vector<std::vector<std::string>> Launches;
  for (int I = 0; I < Number; ++I) {
    int Samples = Count / Number + (I < Count % Number);
    Launches.push_back(
        {"--time=" + fixed(std::max<int64_t>(Micros * Samples / Count, 1), 6),
         "--count=" + std::to_string(Samples)});
  }
  std::string Text;
  int Status = 0;
  Opts.ProfileBuild = O.ProfileBuild;
  if (!O.ProfileBuild.empty()) {
    Opts.OutputFile = Unit + "." + Benches.front().M.Name +
                      (Benches.front().M.Arg.empty()
                           ? ""
                           : "-" + Benches.front().M.Arg) +
                      ".profile";
#ifdef _WIN32
    Opts.OutputFile += ".exe";
#endif
  }
  if (!buildAndRun(Benches.front().M.File, "p3bench_runner", Source,
                   std::move(Opts), Launches, Text, Status))
    return false;
  if (!O.ProfileBuild.empty())
    return true;
  readResults(Text, Benches);
  for (Bench &B : Benches)
    if (B.M.Status == "ok" &&
        samplesOf(B.Samples).size() == static_cast<size_t>(Count))
      summarize(B);
    else if (B.M.Status != "fail" || B.M.Message.empty()) {
      B.M.Status = "fail";
      B.M.Message = "the benchmark program stopped (exit status " +
                    std::to_string(Status) + ")";
      B.Samples.clear();
      B.Iters.clear();
      B.Allocs.clear();
      B.Bytes.clear();
    } else {
      B.Samples.clear();
      B.Iters.clear();
      B.Allocs.clear();
      B.Bytes.clear();
    }
  return true;
}

std::string quoted(llvm::StringRef S) {
  std::string Out;
  llvm::raw_string_ostream OS(Out);
  OS << llvm::json::Value(S.str());
  return Out;
}

std::string jsonOf(const Options &O, const std::vector<Bench> &All,
                   unsigned Passed, unsigned Failed) {
  std::string Out = "{\"benchmarks\":[";
  bool First = true;
  for (const Bench &B : All) {
    if (!First)
      Out += ",";
    First = false;
    Out += "{";
    if (!B.Allocs.empty())
      Out += "\"allocs\":" + B.Allocs + ",";
    if (B.Verdict)
      Out += "\"before\":" + fixed(B.Before, 3) + ",";
    if (!B.Bytes.empty())
      Out += "\"bytes\":" + B.Bytes + ",";
    if (B.Verdict)
      Out += std::string("\"change\":") + (B.Change < 0 ? "-" : "") +
             fixed(B.Change < 0 ? -B.Change : B.Change, 1) + ",";
    Out += "\"file\":" + quoted(B.M.File);
    if (!B.Iters.empty())
      Out += ",\"iterations\":" + B.Iters;
    Out += ",\"line\":" + std::to_string(B.M.Line);
    if (!B.M.Message.empty())
      Out += ",\"message\":" + quoted(B.M.Message);
    Out += ",\"name\":" + quoted(fullName(B));
    if (!B.Ns.empty())
      Out += ",\"ns\":" + B.Ns + ",\"samples\":[" + B.Samples +
             "],\"spread\":" + B.Mad;
    if (!B.M.Status.empty())
      Out += ",\"status\":" + quoted(B.M.Status);
    if (B.Verdict)
      Out += ",\"verdict\":" + quoted(B.Verdict);
    Out += "}";
  }
  Out += "],\"failed\":" + std::to_string(Failed) + ",\"p3Bench\":1,\"passed\":" +
         std::to_string(Passed) + "}\n";
  return Out;
}

/// A decimal number above 0 and at most Max, with a point if Point allows.
bool number(llvm::StringRef S, bool Point, double Max) {
  if (S.empty() || S.size() > 12 ||
      S.find_first_not_of(Point ? "0123456789." : "0123456789") !=
          llvm::StringRef::npos ||
      S.count('.') > 1 || S.front() == '.' || S.back() == '.')
    return false;
  double V = 0;
  return !S.getAsDouble(V) && V > 0 && V <= Max;
}

} // namespace

int p3::runBench(llvm::ArrayRef<const char *> Args) {
  Options O;
  for (size_t I = 0; I < Args.size(); ++I) {
    llvm::StringRef A = Args[I];
    if (A == "--list")
      O.List = true;
    else if (A == "--json")
      O.Json = true;
    else if (A.consume_front("--filter="))
      O.Filter = A.str();
    else if (A.consume_front("--time=")) {
      if (!number(A, true, 3600)) {
        llvm::errs() << "p3: error: --time needs a number of seconds, up to "
                        "3600\n";
        return 1;
      }
      O.Time = A.str();
    } else if (A.consume_front("--count=")) {
      if (!number(A, false, 1000)) {
        llvm::errs() << "p3: error: --count needs a number of samples, 1 to "
                        "1000\n";
        return 1;
      }
      O.Count = A.str();
    } else if (A.consume_front("--profile-build="))
      O.ProfileBuild = A.str();
    else if (A.consume_front("--save="))
      O.Save = A.str();
    else if (A.consume_front("--compare="))
      O.Compare = A.str();
    else if (A.consume_front("--fail-above=")) {
      if (!number(A, true, 1000000)) {
        llvm::errs() << "p3: error: --fail-above needs a percentage above 0\n";
        return 1;
      }
      O.FailAbove = A.str();
    } else if (A.size() == 3 && A.starts_with("-O") && A[2] >= '0' &&
               A[2] <= '3')
      O.OptLevel = A[2] - '0';
    else if (A == "-I" && I + 1 < Args.size())
      O.IncludeDirs.push_back(Args[++I]);
    else if (A.starts_with("-I") && A.size() > 2)
      O.IncludeDirs.push_back(A.drop_front(2).str());
    else if (A == "-h" || A == "--help") {
      usage(llvm::outs());
      return 0;
    } else if (A.starts_with("-") && A != "-") {
      llvm::errs() << "p3: error: unknown option '" << A << "' of 'p3 bench'\n";
      usage(llvm::errs());
      return 1;
    } else
      O.Inputs.push_back(A.str());
  }
  if (!O.FailAbove.empty() && O.Compare.empty()) {
    llvm::errs() << "p3: error: --fail-above needs --compare=FILE\n";
    return 1;
  }
  if (O.List) { // (nothing runs: nothing to save or compare)
    O.Save.clear();
    O.Compare.clear();
  }
  std::map<std::string, Baseline> Old;
  if (!O.Compare.empty() && !readBaseline(O.Compare, Old))
    return 1;
  if (O.Inputs.empty()) { // the project's "benches"
    CompilerOptions Opts = baseOptions(O.IncludeDirs);
    Opts.InputFile = "p3bench_runner.pas"; // (in the current directory)
    SourceManager SM;
    DiagnosticsEngine Diags(SM, llvm::errs());
    if (!applyProjectFile(Opts, SM, Diags))
      return 1;
    O.Inputs = Opts.BenchPaths;
    if (O.Inputs.empty()) {
      llvm::errs() << "p3: error: 'p3 bench' needs a file or directory with "
                      "benchmarks (or \"benches\" in the project file)\n";
      usage(llvm::errs());
      return 1;
    }
  }
  std::vector<std::string> Files;
  bool OK = expandInputs(O.Inputs, Files);

  // every benchmark first: the table's width, and a compile error early
  std::vector<std::vector<Bench>> Units;
  size_t Width = 5;
  for (const std::string &F : Files) {
    std::vector<Marked> Found;
    if (!findMarked(F, O.IncludeDirs, "bench", Found)) {
      OK = false;
      continue;
    }
    std::vector<Bench> Benches;
    for (Marked &M : Found) {
      Bench B;
      B.M = std::move(M);
      if (B.M.Arg == "?") {
        llvm::errs() << "p3: error: " << B.M.File << ":" << B.M.Line
                     << ": the sizes of [Bench] must be integer literals\n";
        OK = false;
        continue;
      }
      if (!O.Filter.empty() &&
          fullName(B).find(O.Filter) == std::string::npos)
        continue;
      Width = std::max(Width, fullName(B).size());
      Benches.push_back(std::move(B));
    }
    if (!Benches.empty())
      Units.push_back(std::move(Benches));
  }

  if (!O.ProfileBuild.empty()) { // one benchmark, built and not run
    std::vector<Bench> Matches, Exact;
    for (const std::vector<Bench> &Benches : Units)
      for (const Bench &B : Benches) {
        Matches.push_back(B);
        if (fullName(B) == O.Filter)
          Exact.push_back(B);
      }
    if (Exact.size() == 1)
      Matches = Exact;
    if (Matches.size() != 1) {
      if (Matches.empty())
        llvm::errs() << "p3: error: no benchmark matches '" << O.Filter
                     << "'\n";
      else {
        llvm::errs() << "p3: error: '" << O.Filter
                     << "' matches several benchmarks:";
        for (const Bench &B : Matches)
          llvm::errs() << " " << fullName(B);
        llvm::errs() << "\n";
      }
      return 1;
    }
    return OK && runUnit(O, Matches) ? 0 : 1;
  }

  bool Table = !O.List && !O.Json;
  if (Table && !Units.empty()) {
    llvm::outs() << padRight("bench", Width);
    if (O.Compare.empty())
      llvm::outs() << padLeft("time/op", 11) << padLeft("spread", 11)
                   << padLeft("allocs/op", 11) << padLeft("B/op", 11) << "\n";
    else
      llvm::outs() << padLeft("before", 11) << padLeft("now", 11)
                   << padLeft("allocs/op", 13) << "  change\n";
  }
  std::vector<Bench> All;
  unsigned Passed = 0, Failed = 0, Slower = 0;
  for (std::vector<Bench> &Benches : Units) {
    if (!O.List) {
      llvm::outs().flush();
      if (!runUnit(O, Benches)) {
        OK = false;
        continue;
      }
    }
    for (Bench &B : Benches) {
      Passed += B.M.Status == "ok";
      Failed += B.M.Status == "fail";
      if (!O.Compare.empty())
        compare(B, Old);
      if (!O.FailAbove.empty() && B.Verdict &&
          llvm::StringRef(B.Verdict) == "slower" &&
          B.Change * 100 > thousandths(O.FailAbove))
        ++Slower;
      if (Table) {
        if (B.M.Status == "ok" && !O.Compare.empty()) {
          std::string What = !B.Verdict ? "new"
                             : llvm::StringRef(B.Verdict) == "same"
                                 ? "~ (within noise)"
                                 : signedPercent(B.Change) + "%";
          llvm::outs() << padRight(fullName(B), Width)
                       << padLeft(B.Verdict ? shownTime(B.Before) : "-", 11)
                       << padLeft(shownTime(B.Ps), 11)
                       << padLeft(B.BeforeAllocs >= 0 &&
                                          B.BeforeAllocs !=
                                              thousandths(B.Allocs)
                                      ? shownCount(B.BeforeAllocs) + " -> " +
                                            shownCount(thousandths(B.Allocs))
                                      : shownCount(thousandths(B.Allocs)),
                                  13)
                       << "  " << What << "\n";
        } else if (B.M.Status == "ok")
          llvm::outs() << padRight(fullName(B), Width)
                       << padLeft(shownTime(B.Ps), 11)
                       << padLeft("+/-" + fixed((B.Spread + 50) / 100, 1) + "%",
                                  11)
                       << padLeft(shownCount(thousandths(B.Allocs)), 11)
                       << padLeft(std::to_string(
                                      (thousandths(B.Bytes) + 500) / 1000),
                                  11)
                       << "\n";
        else
          llvm::outs() << "FAIL  " << fullName(B) << ": " << B.M.Message << "\n";
      }
      All.push_back(std::move(B));
    }
  }

  if (!O.Save.empty()) {
    std::error_code EC;
    llvm::raw_fd_ostream Out(O.Save, EC);
    if (!EC)
      Out << jsonOf(O, All, Passed, Failed);
    if (EC || Out.has_error()) {
      llvm::errs() << "p3: error: cannot write '" << O.Save << "'\n";
      Out.clear_error();
      OK = false;
    }
  }

  if (O.Json)
    llvm::outs() << jsonOf(O, All, Passed, Failed);
  else if (O.List)
    for (const Bench &B : All)
      llvm::outs() << fullName(B) << " (" << B.M.File << ":" << B.M.Line
                   << ")\n";
  else if (All.empty() && OK)
    llvm::outs() << "p3 bench: no benchmarks\n";
  else if (Failed)
    llvm::outs() << "p3 bench: " << Failed << " failed\n";
  if (Slower && Table)
    llvm::outs() << "p3 bench: " << Slower << " slower by more than "
                 << O.FailAbove << "%\n";
  return (OK && Failed == 0 && Slower == 0) ? 0 : 1;
}
