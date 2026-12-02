class DeferredCompController < ApplicationController
  def show
    @summary = DeferredComp::Summary.new(Current.family)
    @breadcrumbs = [ [ t("breadcrumbs.home"), root_path ], [ t("deferred_comp.title"), nil ] ]
  end
end
