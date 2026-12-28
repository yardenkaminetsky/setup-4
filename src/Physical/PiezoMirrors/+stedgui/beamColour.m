function col = beamColour(img, bayer, stride)
% stedgui.beamColour - which colour of light a colour-camera picture holds:
% the light above the background, summed per colour over the whole
% picture, per pixel of that colour (the two green pixels of each 2x2
% block do not count double).
%
%   col = stedgui.beamColour(img, cam.bayer)
%   col = stedgui.beamColour(img, cam.bayer, 2)   % every 2nd block: faster
%
%   col.name   'red', 'green' or 'blue' - or '' = unclear: not a colour
%              camera, too little light (the beam off the camera), or no
%              colour at least MARGIN x the next
%   col.rgb    light per pixel of each colour (counts above the background)
%   col.ratio  the most / the second most
%   col.why    the same in words
%
% Background = each colour's median over the picture; a pixel counts as
% lit when it is 5 noise widths above it.

MARGIN = 1.3;                                   % "clearly the most"
MIN_PX = 20;                                    % lit pixels needed to tell
col = struct('name', '', 'rgb', [NaN NaN NaN], 'ratio', NaN, 'why', '');
if nargin < 3 || isempty(stride), stride = 1; end
if isempty(img) || numel(bayer) ~= 4
    col.why = 'not a colour camera';
    return
end
pat = lower(char(bayer));
s = 2 * stride;
P = {img(1:s:end, 1:s:end), img(1:s:end, 2:s:end), img(2:s:end, 1:s:end), img(2:s:end, 2:s:end)};
S = zeros(1, 4); nLit = zeros(1, 4);
for k = 1:4
    v = double(P{k}(:));
    if isempty(v), col.why = 'empty picture'; return; end
    bg = median(v);
    sig = max(1.4826 * median(abs(v(1:7:end) - bg)), 1);
    d = v - bg;
    lit = d > 5 * sig;
    S(k) = sum(d(lit)) / numel(v);
    nLit(k) = nnz(lit) * stride^2;
end
letters = 'rgb'; names = {'red', 'green', 'blue'};
n = zeros(1, 3);
for j = 1:3
    sel = pat == letters(j);
    col.rgb(j) = mean(S(sel));
    n(j) = mean(nLit(sel));
end
[srt, ord] = sort(col.rgb, 'descend');
amounts = sprintf('red %.3g, green %.3g, blue %.3g', col.rgb);
if n(ord(1)) < MIN_PX
    col.why = 'too little light on the camera to tell';
    return
end
col.ratio = srt(1) / max(srt(2), eps);
if col.ratio < MARGIN
    col.why = sprintf('no colour clearly the most (%s)', amounts);
    return
end
col.name = names{ord(1)};
col.why = sprintf('%s: %.1fx the next (%s)', col.name, min(col.ratio, 99), amounts);
end
