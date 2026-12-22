function [kind, n] = greenMoveBox(q, def)
%GREENMOVEBOX  The move box of alignGreenTwoZ: a steps field and three buttons.
%   [kind, n] = greenMoveBox(q, def)  q = the text, def = the steps shown first.
%   kind 'move' (n = the steps typed, + or -), 'next' (done with this part,
%   go on to the next part; n = 0) or 'stop' (n = NaN; also closing the box).
kind = 'stop'; n = NaN;
f = figure('Name', 'alignGreenTwoZ: move?', 'NumberTitle', 'off', 'MenuBar', 'none', 'ToolBar', 'none', ...
    'Units', 'pixels', 'Position', [400 400 520 230], 'WindowStyle', 'modal', 'Resize', 'off');
uicontrol(f, 'Style', 'text', 'Units', 'pixels', 'Position', [15 95 490 125], 'String', q, ...
    'HorizontalAlignment', 'left', 'FontSize', 10);
uicontrol(f, 'Style', 'text', 'Units', 'pixels', 'Position', [15 62 60 22], 'String', 'steps:', ...
    'HorizontalAlignment', 'left', 'FontSize', 10);
ed = uicontrol(f, 'Style', 'edit', 'Units', 'pixels', 'Position', [75 62 120 26], 'String', def, 'FontSize', 11);
msg = uicontrol(f, 'Style', 'text', 'Units', 'pixels', 'Position', [205 62 300 22], 'String', '', ...
    'ForegroundColor', [0.8 0 0], 'HorizontalAlignment', 'left');
uicontrol(f, 'Style', 'pushbutton', 'Units', 'pixels', 'Position', [15 15 150 34], 'String', 'Move these steps', ...
    'FontWeight', 'bold', 'Callback', @(~, ~) pressMove());
uicontrol(f, 'Style', 'pushbutton', 'Units', 'pixels', 'Position', [180 15 170 34], 'String', 'Done - next part', ...
    'Callback', @(~, ~) done('next', 0));
uicontrol(f, 'Style', 'pushbutton', 'Units', 'pixels', 'Position', [365 15 140 34], 'String', 'STOP', ...
    'Callback', @(~, ~) done('stop', NaN));
uicontrol(ed);
uiwait(f);
if isgraphics(f), delete(f); end

    function pressMove()
        v = str2double(get(ed, 'String'));
        if ~isfinite(v), set(msg, 'String', 'not a number'); return; end
        done('move', round(v));
    end

    function done(k, v)
        kind = k; n = v;
        uiresume(f);
    end
end
