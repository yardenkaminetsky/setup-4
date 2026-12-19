function value = newStripScanSimulatedMeasurement(integrationTimeMs, positionUm, context) %#ok<INUSD>
% Replace this callback with acquisition later: value = f(ms, xyzUm, context).
% integrationTimeMs is PHOTON ACQUISITION duration, never a settling/idle delay.
% This simulator returns immediately, touches no hardware, and yields a.u.
% A future callback must cooperate with context.IsStopped() and return a scalar.
    validateattributes(integrationTimeMs, {'numeric'}, {'real','finite','scalar','positive'});
    value = 1000 * rand();
end
