//! A message about metadesk text: what is wrong at a byte offset
//! (`MD_Msg`, `src/mdesk/mdesk.h`, commit d33d0a49 of EpicGames/raddebugger;
//! MIT, Copyright (c) Epic Games Tools).

pub const Kind = enum { warning, err };

kind: Kind,
offset: usize,
string: []const u8,
