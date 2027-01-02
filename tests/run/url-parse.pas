{ Unit url: URL parsing, formatting, percent-encoding, query strings, resolution.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/url-parse.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/url-parse.expected
}
{$H+}
program url_test;
uses SysUtils, url;

var
  U: TUrl;
  Q: TUrlParamArray;
  Val: string;
begin
  U := UrlParse('HTTPS://user:pass@Example.COM:8443/a/b?k=hello+world&n=2#top');
  WriteLn('scheme=', U.Scheme, ' user=', U.UserInfo, ' host=', U.Host, ' port=', U.Port);
  WriteLn('path=', U.Path, ' query=', U.Query, ' frag=', U.Fragment);
  WriteLn('fmt=', UrlFormat(U));

  WriteLn('enc=', UrlEncode('a b/c&d=1', True));
  WriteLn('dec=', UrlDecode('a+b%2Fc%26d%3D1', True));

  Q := UrlParseQuery(U.Query);
  WriteLn('qlen=', Length(Q), ' k0=', Q[0].Key, '=', Q[0].Value);
  WriteLn('get=', UrlGetQueryParam(U.Query, 'n', Val), ':', Val);
  WriteLn('build=', UrlBuildQuery([UP('q', 'hello world'), UP('p', '1')]));

  WriteLn('res1=', UrlResolve('https://example.com/a/b/c.html', '../d.html?x=1'));
  WriteLn('res2=', UrlResolve('https://example.com/a/b', '/root/page'));
  WriteLn('res3=', UrlResolve('https://example.com/a/b', 'https://other.org/z'));
end.
