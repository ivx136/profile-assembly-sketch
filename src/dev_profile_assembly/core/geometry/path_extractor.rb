# frozen_string_literal: true

module DevName
  module ProfileAssembly
    module Core
      module Geometry
        # Raised when the selection cannot form one open path or closed loop.
        class PathError < StandardError; end

        # Points remain in SketchUp inches. A loop omits its repeated start point.
        PathData = Struct.new(:points, :closed, :segment_count, keyword_init: true)

        module PathExtractor
          EMPTY_PATH = 'Select at least one valid non-zero edge.'

          def self.extract(entities)
            raise PathError, EMPTY_PATH unless entities.respond_to?(:each)

            graph = Graph.new
            seen = {}.compare_by_identity
            entities.each do |edge|
              next unless edge.is_a?(Sketchup::Edge) && edge.valid?
              next if seen.key?(edge)

              seen[edge] = true
              graph.add_edge(edge.start, edge.end)
            end
            graph.path_data
          end

          # Node IDs follow input order, including the direction of the first edge.
          class Graph
            POSITION_TOLERANCE_IN = 0.001

            def initialize
              @points = []
              @neighbors = []
              @vertex_ids = {}.compare_by_identity
              @cells = {}
              @segment_count = 0
            end

            def add_edge(first, last)
              return unless first && last

              a = first.position
              b = last.position
              return if same_position?(a, b)

              from = @vertex_ids[first] ||= node_id(a)
              to = @vertex_ids[last] ||= node_id(b)
              if from == to
                raise PathError,
                      'Ambiguous edge topology: edge endpoints collapse to the same vertex within tolerance.'
              end

              if @neighbors[from].include?(to)
                raise PathError, 'Duplicate or overlapping edges are not supported.'
              end
              if @neighbors[from].size == 2 || @neighbors[to].size == 2
                raise PathError, 'Branching paths are not supported. Select a single contiguous path.'
              end

              @neighbors[from] << to
              @neighbors[to] << from
              @segment_count += 1
            end

            def path_data
              raise PathError, EMPTY_PATH if @segment_count.zero?

              endpoints = @neighbors.each_index.select { |id| @neighbors[id].size == 1 }
              unless endpoints.empty? || endpoints.size == 2
                raise PathError, 'Disconnected or invalid path topology.'
              end

              closed = endpoints.empty?
              points = traverse(endpoints.first || 0)
              if closed && points.size < 3
                raise PathError, 'Closed loop must contain at least 3 unique vertices.'
              end

              PathData.new(points: points, closed: closed, segment_count: @segment_count)
            end

            private

            def same_position?(a, b)
              # Distance-only point doubles inherit identity equality from BasicObject.
              return a == b unless a.method(:==).owner == BasicObject

              a.distance(b) <= POSITION_TOLERANCE_IN
            end

            # Search adjacent cells too, so a cell boundary never separates close points.
            def node_id(point)
              x, y, z = [point.x, point.y, point.z].map { |value| (value.to_f / POSITION_TOLERANCE_IN).floor }
              (x - 1).upto(x + 1) do |i|
                (y - 1).upto(y + 1) do |j|
                  (z - 1).upto(z + 1) do |k|
                    candidates = @cells[[i, j, k]]
                    next unless candidates

                    match = candidates.find { |id| same_position?(@points[id], point) }
                    return match if match
                  end
                end
              end

              id = @points.size
              (@cells[[x, y, z]] ||= []) << id
              @points << point
              @neighbors << []
              id
            end

            # With degree at most two, there is only one way forward after the first step.
            def traverse(start)
              previous = nil
              current = start
              points = [@points[start]]
              visited = 0
              while (following = @neighbors[current].find { |id| id != previous })
                visited += 1
                break if following == start

                previous, current = current, following
                points << @points[current]
              end

              if visited != @segment_count
                raise PathError, 'Disconnected edges detected. Select a single contiguous path.'
              end

              points
            end
          end
          private_constant :Graph
        end
      end
    end
  end
end
