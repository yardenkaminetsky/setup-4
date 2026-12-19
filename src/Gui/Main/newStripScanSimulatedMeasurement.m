function value = newStripScanSimulatedMeasurement(integrationTimeMs, ~, context)
% Random-mode callback: values = f(ms, xyzUm, context), one per detector.
% integrationTimeMs is PHOTON ACQUISITION duration, never a settling/idle delay.
% This simulator returns immediately, touches no hardware, and yields a.u.
% Naive mode uses the separate NewStripScanAcquisition lifecycle instead.
    validateattributes(integrationTimeMs, {'numeric'}, {'real','finite','scalar','positive'});
    channels = 1;
    if isfield(context, 'Plan'); channels = context.Plan.ChannelCount; end
    value = 1000 * rand(1, channels);
end
