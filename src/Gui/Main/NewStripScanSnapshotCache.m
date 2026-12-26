classdef NewStripScanSnapshotCache < handle
    % Single-use controller snapshot, valid for at most 5 ms without yielding.
    properties (Access = private)
        Value = []
        StoredAt = -Inf
        Clock
    end
    methods
        function obj = NewStripScanSnapshotCache(clock)
            if nargin < 1
                origin = tic;
                clock = @() toc(origin);
            end
            obj.Clock = clock;
        end
        function store(obj,value)
            obj.Value = value;
            obj.StoredAt = obj.Clock();
        end
        function [value,reused] = take(obj)
            age = obj.Clock()-obj.StoredAt;
            reused = ~isempty(obj.Value) && age >= 0 && age <= 0.005;
            value = [];
            if reused; value = obj.Value; end
            obj.invalidate();
        end
        function invalidate(obj)
            obj.Value = [];
            obj.StoredAt = -Inf;
        end
    end
end
