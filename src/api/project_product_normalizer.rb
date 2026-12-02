require 'uri'

module SuTakeoff
  module Api
    # 项目产品的展示字段与关联字段分开整理，不写入模型，也不额外查询产品目录。
    module ProjectProductNormalizer
      module_function

      def normalize(result, base_url:)
        products = result.is_a?(Hash) ? Array(result['items']) : Array(result)
        products.each_with_object([]) do |item, normalized|
          next unless item.is_a?(Hash)

          catalog_code = optional_text(item['catalog_code'])
          project_code = optional_text(item['project_product_code'])
          normalized << {
            'project_product_id' => item['id'],
            'product_id' => item['product_id'],
            'catalog_code' => catalog_code,
            'product_name' => item['product_name'],
            'project_product_code' => project_code,
            'code' => project_code || catalog_code,
            'name' => item['product_name'],
            'category_id' => optional_text(item['category_id']),
            'category_parent_id' => optional_text(item['category_parent_id']),
            'category_parent_name' => optional_text(item['category_parent_name']),
            'category_name' => optional_text(item['category_name']),
            'brand' => { 'name' => item['brand_name'] },
            'tag_names' => tag_names(item['tag_names']),
            'spec' => optional_text(item['spec']),
            'unit' => optional_text(item['unit']),
            'primary_image_url' => image_url(item['primary_image_url'], base_url) ||
                                   image_url(item['image_url'], base_url)
          }
        end
      end

      # 筛选项：{ category_groups: [{ name, children: [二级目录] }], tags: [...] }。
      # 服务端把没有上级的目录归为以自身为名的分组；非法结构一律剔除，失败时返回空筛选项。
      def normalize_filter_options(result)
        data = result.is_a?(Hash) ? result : {}
        groups = Array(data['category_groups']).each_with_object([]) do |group, list|
          next unless group.is_a?(Hash)

          name = optional_text(group['name'])
          next unless name

          children = Array(group['children']).map { |child| optional_text(child) }.compact.uniq
          list << { 'name' => name, 'children' => children.empty? ? [name] : children }
        end
        { 'category_groups' => groups, 'tags' => tag_names(data['tags']).uniq }
      end

      # 前端对标签调用 join/forEach，非数组或非字符串元素一律剔除。
      def tag_names(value)
        return [] unless value.is_a?(Array)

        value.map { |tag| optional_text(tag) }.compact
      end

      def optional_text(value)
        return nil unless value.is_a?(String)

        text = value.strip
        text.empty? ? nil : text
      end

      # HtmlDialog 从 file:// 加载；相对图片地址须以 API 地址解析。
      # 仅接受网络图片，避免响应中的本地文件地址或脚本协议进入页面。
      def image_url(value, base_url)
        value = optional_text(value)
        return nil unless value

        uri = URI.parse(value)
        uri = URI.join("#{base_url.to_s.sub(%r{/+\z}, '')}/", value) unless uri.absolute?
        return nil unless %w[http https].include?(uri.scheme&.downcase)
        return nil if uri.host.to_s.empty? || uri.userinfo

        uri.to_s
      rescue URI::InvalidURIError, URI::BadURIError
        nil
      end
    end
  end
end
