function [name, word, strong, light] = pairColour(groupOrPair)
% stedgui.pairColour - the beam colour of a mirror group or pair, and how
% the window shows it.
%
%   'sted' / 'red'  -> 'red'   ('STED (red)')
%   'green'         -> 'green' ('green')
%   anything else   -> ''      (no colour: no check, plain look)
%
% strong: a background for the selected pair / mirror (white text on it);
% light: a tint for the buttons that move it.

switch lower(char(groupOrPair))
    case {'sted', 'red'}
        name = 'red';   word = 'STED (red)';
        strong = [0.78 0.16 0.16]; light = [1.00 0.86 0.86];
    case 'green'
        name = 'green'; word = 'green';
        strong = [0.13 0.55 0.22]; light = [0.85 0.96 0.86];
    otherwise
        name = '';      word = '';
        strong = [0.96 0.96 0.96]; light = [0.96 0.96 0.96];
end
end
