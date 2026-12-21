function cal = calibrateGreenMirrors(opts)
% calibrateGreenMirrors - the green mirror calibration: green1 and green2, green on, STED AOM off, the spot
% centred first with green2; the lasers back as they were at the end.
% It is calibrateLaserMirrors('green', opts) - see there for the options.
%
%   cal = calibrateGreenMirrors();
%   cal = calibrateGreenMirrors(struct('steps', 300, 'cycles', 3));

if nargin < 1 || isempty(opts), opts = struct(); end
cal = calibrateLaserMirrors('green', opts);
end
