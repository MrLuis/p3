#include "UnitTest.h"

#include "p3/LSP/Positions.h"
#include "p3/LSP/Transport.h"

#include <cstdio>
#include <string>

using namespace p3::lsp;

TEST(LspPositions, Ascii) {
  std::string T = "ab\ncd\n";
  Position P = positionAt(T, 4, PosEncoding::UTF16);
  EXPECT_EQ(P.Line, 1u);
  EXPECT_EQ(P.Character, 1u);
  EXPECT_EQ(offsetAt(T, P, PosEncoding::UTF16), 4u);
  P = positionAt(T, 0, PosEncoding::UTF8);
  EXPECT_EQ(P.Line, 0u);
  EXPECT_EQ(P.Character, 0u);
  // past the end: the end
  P = positionAt(T, 100, PosEncoding::UTF8);
  EXPECT_EQ(P.Line, 2u);
  EXPECT_EQ(P.Character, 0u);
}

TEST(LspPositions, Utf16CountsCodeUnits) {
  // é is 2 bytes, 1 unit; the emoji 4 bytes, 2 units
  std::string T = "a\xC3\xA9\xF0\x9F\x98\x80z";
  size_t Z = T.size() - 1;
  EXPECT_EQ(positionAt(T, Z, PosEncoding::UTF16).Character, 4u);
  EXPECT_EQ(positionAt(T, Z, PosEncoding::UTF8).Character, 7u);
  EXPECT_EQ(offsetAt(T, {0, 4}, PosEncoding::UTF16), Z);
  EXPECT_EQ(offsetAt(T, {0, 7}, PosEncoding::UTF8), Z);
  // inside a sequence: the start of it
  EXPECT_EQ(positionAt(T, 2, PosEncoding::UTF16).Character, 1u);
}

TEST(LspPositions, CrLfAndTabs) {
  std::string T = "a\tb\r\ncd\r\n";
  // a tab is one character
  EXPECT_EQ(positionAt(T, 2, PosEncoding::UTF16).Character, 2u);
  // the CR belongs to the line end
  Position P = positionAt(T, 3, PosEncoding::UTF16);
  EXPECT_EQ(P.Line, 0u);
  EXPECT_EQ(P.Character, 3u);
  EXPECT_EQ(positionAt(T, 5, PosEncoding::UTF16).Line, 1u);
  // a character past the end of the line stops at it, before the CR
  EXPECT_EQ(offsetAt(T, {0, 50}, PosEncoding::UTF16), 3u);
  EXPECT_EQ(offsetAt(T, {5, 0}, PosEncoding::UTF16), T.size());
}

TEST(LspUri, RoundTrip) {
  std::string Path;
  EXPECT_TRUE(uriToPath("file:///a/b%20c.pas", Path));
  EXPECT_EQ(Path, std::string("/a/b c.pas"));
  EXPECT_EQ(pathToUri("/a/b c.pas"), std::string("file:///a/b%20c.pas"));
  EXPECT_TRUE(uriToPath("file:///C:/x/y.pas", Path));
  EXPECT_EQ(Path, std::string("C:/x/y.pas"));
  EXPECT_EQ(pathToUri("C:\\x\\y.pas"), std::string("file:///C:/x/y.pas"));
  EXPECT_TRUE(uriToPath("file://localhost/q.pas", Path));
  EXPECT_EQ(Path, std::string("/q.pas"));
  EXPECT_TRUE(!uriToPath("untitled:Untitled-1", Path));
  EXPECT_TRUE(!uriToPath("file://server/share/x.pas", Path));
  EXPECT_EQ(pathToUri("/\xC3\xA9"), std::string("file:///%C3%A9"));
  EXPECT_TRUE(uriToPath("file:///%C3%A9", Path));
  EXPECT_EQ(Path, std::string("/\xC3\xA9"));
}

TEST(LspTransport, Framing) {
  std::FILE *F = std::tmpfile();
  writeMessage(F, "{\"a\":1}");
  writeMessage(F, "");
  std::fputs("Content-Type: x\r\ncontent-length: 2\r\n\r\n[]", F);
  std::fputs("Content-Length: 99\r\n\r\nshort", F);
  std::rewind(F);
  std::string Body;
  EXPECT_TRUE(readMessage(F, Body));
  EXPECT_EQ(Body, std::string("{\"a\":1}"));
  EXPECT_TRUE(readMessage(F, Body));
  EXPECT_EQ(Body, std::string(""));
  EXPECT_TRUE(readMessage(F, Body)); // other headers ignored, name in any case
  EXPECT_EQ(Body, std::string("[]"));
  EXPECT_TRUE(!readMessage(F, Body)); // truncated
  EXPECT_TRUE(!readMessage(F, Body)); // end of input
  std::fclose(F);
}
