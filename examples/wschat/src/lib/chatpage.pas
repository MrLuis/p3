unit chatpage;
{ The chat's page: HTML and the script that talks to /chat. }
{$H+}
interface

function ChatPageHtml: string;

implementation

function ChatPageHtml: string;
begin
  Result := `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>p3 chat</title>
<style>
  body { font: 16px system-ui, sans-serif; max-width: 40rem; margin: 2rem auto; padding: 0 1rem; }
  #log { border: 1px solid #ccc; border-radius: 6px; height: 22rem; overflow-y: auto; padding: .5rem; }
  #log p { margin: .2rem 0; }
  .room { color: #777; font-style: italic; }
  form { display: flex; gap: .5rem; margin-top: .5rem; }
  input { flex: 1; font: inherit; padding: .4rem; }
</style>
</head>
<body>
<h1>p3 chat</h1>
<div id="log"></div>
<form id="f"><input id="t" autocomplete="off" placeholder="Say something" autofocus><button>Send</button></form>
<script>
  const log = document.getElementById('log');
  const ws = new WebSocket('ws://' + location.host + '/chat');
  function add(who, text) {
    const p = document.createElement('p');
    if (who === 'room') p.className = 'room';
    p.textContent = (who === 'room' ? '' : who + ': ') + text;
    log.appendChild(p);
    log.scrollTop = log.scrollHeight;
  }
  ws.onmessage = e => { const m = JSON.parse(e.data); add(m.who, m.text); };
  ws.onclose = e => add('room', 'disconnected (' + e.code + ')');
  document.getElementById('f').onsubmit = e => {
    e.preventDefault();
    const t = document.getElementById('t');
    if (t.value) { ws.send(t.value); t.value = ''; }
  };
</script>
</body>
</html>
`;
end;

end.
