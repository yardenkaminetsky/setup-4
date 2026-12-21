function cal = calibrateRedMirrors(opts)
% calibrateRedMirrors - the red mirror calibration: sted1 and sted2, STED AOM on, green off, the spot
% centred first with sted1; the lasers back as they were at the end.
% It is calibrateLaserMirrors('red', opts) - see there for the options.
%
%   cal = calibrateRedMirrors();
%   cal = calibrateRedMirrors(struct('steps', 300, 'cycles', 3));

if nargin < 1 || isempty(opts), opts = struct(); end
cal = calibrateLaserMirrors('red', opts);
end
