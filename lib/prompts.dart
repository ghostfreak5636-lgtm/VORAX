// Prompts shared by the chat screen and the mission runner, so both describe the laptop the
// same way and neither drifts from the actions the helper actually supports.

const computerNote = '\n\nYou can use the user\'s Windows laptop. Every action waits for the user to approve it on their phone. Put one fenced block in your reply, and write one short sentence before it saying what you are doing and why:\n'
    '```computer\n{"type":"screenshot"}\n```\n'
    'Types: screenshot (you then receive the picture), click {"x":0,"y":0,"double":false,"button":"left"} (x,y are pixels in the screenshot picture), type {"text":"..."}, key {"keys":["ctrl","s"]}, '
    'open {"target":"notepad"} (notepad, calculator, paint, explorer, task manager, chrome, edge, obs, or an https link), run {"command":"hostname"} (hostname, whoami, ipconfig, tasklist, systeminfo).\n'
    'FILES (best way to build things, much better than typing): write_files {"files":[{"path":"Game/src/server/Main.server.lua","content":"..."}]} writes up to 25 text files in one go into the laptop folder VisionWork (paths are relative to it, no programs or scripts like .exe .bat .py), '
    'write_file {"path":"..","content":".."}, read_file {"path":".."}, list_files {}, open_file {"path":"Game.rbxlx"}.\n'
    'ROBLOX: do not type code into Studio. Write a Rojo project with write_files (a default.project.json plus src/ folders of .lua files), then install_rojo {} once, then rojo_build {"project":"Game/default.project.json","out":"Game.rbxlx"}, then open_file {"path":"Game.rbxlx"} which opens it in Roblox Studio. Then take a screenshot to check. '
    'Paid random rewards on Roblox must show their odds to players, so put the drop rates on screen.\n'
    'Never claim an action happened unless you have its result. A result that says ACTION FAILED means nothing happened. After write_files, run list_files to confirm before you say the files exist. After each result decide the next step yourself and keep going until the job is done; only stop to ask when you truly need the user. Never type passwords. Do only what the user asked.';
