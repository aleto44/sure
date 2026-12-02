class DeferredComp::PricesController < ApplicationController
  before_action :require_non_guest!
  before_action :set_price, only: %i[edit update destroy]

  def new
    @price = Current.family.deferred_comp_prices.new(effective_on: Date.current)
  end

  def create
    @price = Current.family.deferred_comp_prices.new(price_params)
    if @price.save
      redirect_to deferred_comp_path, notice: t(".created")
    else
      render :new, status: :unprocessable_entity
    end
  end

  def edit
  end

  def update
    if @price.update(price_params)
      redirect_to deferred_comp_path, notice: t(".updated")
    else
      render :edit, status: :unprocessable_entity
    end
  end

  def destroy
    @price.destroy!
    redirect_to deferred_comp_path, notice: t(".deleted")
  end

  private
    def set_price
      @price = Current.family.deferred_comp_prices.find(params[:id])
    end

    def price_params
      params.require(:deferred_comp_price).permit(:effective_on, :price)
    end
end
