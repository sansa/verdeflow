class Resources::ChannelRevision < Resources::Record
  belongs_to :channel, class_name: "Resources::Channel", inverse_of: :revisions

  validates :version, numericality: { only_integer: true, greater_than: 0 },
    uniqueness: { scope: :channel_id }
  validates :recorded_at, presence: true
end
